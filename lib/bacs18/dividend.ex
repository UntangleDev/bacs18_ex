defmodule Bacs18.Dividend do
  @moduledoc """
  High-level builder and generator for UK Venture Capital Trust (VCT) dividend
  distributions (`Z5`), loan-note/share interest payouts (`Z4`), and share
  redemptions or buybacks (`99`).

  Key safeguards built in by default:

    * **Pre-flight Vocalink modulus checking** (`modulus_check: true`) via
      `Modcheck` across both the VCT's originating account and every investor's
      destination account, returning *all* failing rows together so registrars
      can reconcile exceptions in one pass.
    * **Nonstandard UK account normalisation** (`normalise_accounts: true`) per
      Vocalink Section 2.1.2 (strips hyphens/spaces, zero-pads 6/7-digit accounts,
      and normalises 9-digit Santander and 10-digit NatWest/Co-op/Leeds BS numbers).
    * **Strict positive integer pence amounts** (zero floating-point rounding).
    * **Automatic balancing debit `CONTRA` (`17`)** (`contra: :auto`), including
      splitting if a batch total ever exceeds £999,999,999.99, or `contra: :none`
      for bank portals that generate contras automatically.
    * **Contra spoofing guard**: rejects shareholder payout references equal to
      `"CONTRA"` or starting with `"CONTRA "`.
    * **Optional Bacs charset sanitisation** (`sanitise: true`) for shareholder
      names and references containing accents, lowercase letters, or apostrophes.
    * **Single-day (`100`-byte) and multi-day (`106`-byte)** layouts detected
      automatically when per-payout `:processing_date` values are provided.
  """

  alias Bacs18.{BankValidator, Charset, Error, Generator}
  alias Bacs18.File, as: BacsFile
  alias Bacs18.Labels.{HDR1, HDR2, UHL1, VOL1}
  alias Bacs18.{Record, Submission, TransactionCode}

  @allowed_credit_codes ["Z5", "Z4", "99"]

  @type payout_input :: %{
          required(:sort_code) => String.t(),
          required(:account_number) => String.t(),
          required(:name) => String.t(),
          required(:amount) => pos_integer(),
          required(:reference) => String.t(),
          optional(:bank) => :natwest | :cooperative | :leeds_building_society | :santander | nil,
          optional(:account_type) => String.t(),
          optional(:free_format) => String.t(),
          optional(:transaction_code) => String.t() | :dividend | :interest | :direct_credit,
          optional(:processing_date) => Date.t() | nil
        }

  @type report :: %{
          transaction_code: String.t(),
          serial_number: String.t(),
          sun: String.t(),
          record_length: 100 | 106,
          payout_count: pos_integer(),
          contra_count: non_neg_integer(),
          total_pence: non_neg_integer(),
          total_gbp: String.t(),
          balanced?: boolean(),
          normalised_accounts: non_neg_integer(),
          bank_validation: BankValidator.report() | nil
        }

  @doc """
  Builds a `%Bacs18.Submission{}` and audit `report` for a VCT dividend payout
  run (default transaction code `"Z5"`).
  """
  @spec build(map() | keyword(), keyword()) ::
          {:ok, Submission.t(), report()} | {:error, [Error.t()]}
  def build(params, opts \\ []) when (is_map(params) or is_list(params)) and is_list(opts) do
    params = Map.new(params)
    default_tx = Keyword.get(opts, :default_transaction_code, "Z5")
    sanitise? = Keyword.get(opts, :sanitise, false)
    normalise_accounts? = Keyword.get(opts, :normalise_accounts, true)
    modulus_check? = Keyword.get(opts, :modulus_check, true)
    check_orig? = Keyword.get(opts, :check_originating, true)
    contra_mode = Keyword.get(opts, :contra, :auto)
    line_ending = Keyword.get(opts, :line_ending, :crlf)

    with {:ok, tx_code} <- resolve_credit_code(Map.get(params, :transaction_code, default_tx)),
         {:ok, header_cfg} <-
           validate_header_params(params, sanitise?, normalise_accounts?, opts),
         {:ok, payouts} <- fetch_payouts(params),
         record_length <- resolve_record_length(params, payouts),
         :ok <- validate_run_dates(header_cfg.processing_date, payouts, record_length),
         run_cfg = %{
           header: header_cfg,
           default_tx: tx_code,
           record_length: record_length,
           sanitise?: sanitise?,
           normalise_accounts?: normalise_accounts?,
           modulus_check?: modulus_check?,
           check_orig?: check_orig?
         },
         {:ok, records, norm_count, mod_report} <-
           build_and_validate_payouts(payouts, run_cfg, opts),
         sub_cfg = %{
           record_length: record_length,
           contra_mode: contra_mode,
           line_ending: line_ending
         },
         {:ok, submission} <- assemble_submission(header_cfg, records, sub_cfg, opts) do
      totals = submission.files |> hd() |> BacsFile.compute_totals()
      total_pence = totals.credit_total - totals.contra_credit_total

      report = %{
        transaction_code: tx_code,
        serial_number: header_cfg.serial_number,
        sun: header_cfg.sun,
        record_length: record_length,
        payout_count: length(records),
        contra_count: totals.contra_count,
        total_pence: total_pence,
        total_gbp: format_pence(total_pence),
        balanced?: totals.balanced?,
        normalised_accounts: norm_count,
        bank_validation: mod_report
      }

      {:ok, submission, report}
    else
      {:error, errors} when is_list(errors) -> {:error, errors}
      {:error, %Error{} = err} -> {:error, [err]}
    end
  end

  @doc """
  Builds and encodes a Bacs Standard 18 binary for a VCT dividend run (`"Z5"`),
  returning `{:ok, binary, report}` or `{:error, [%Bacs18.Error{}, ...]}`.
  """
  @spec generate(map() | keyword(), keyword()) ::
          {:ok, binary(), report()} | {:error, [Error.t()]}
  def generate(params, opts \\ []) when (is_map(params) or is_list(params)) and is_list(opts) do
    with {:ok, submission, report} <- build(params, opts),
         gen_opts =
           opts
           |> Keyword.put(:contra, :preserve)
           |> Keyword.put(:modulus_check, false)
           |> Keyword.put(:recalculate_trailers, false),
         {:ok, binary} <- Generator.generate(submission, gen_opts) do
      {:ok, binary, report}
    else
      {:error, errors} when is_list(errors) -> {:error, errors}
      {:error, %Error{} = err} -> {:error, [err]}
    end
  end

  @doc """
  Builds and encodes an interest payout run (default transaction code `"Z4"`).
  """
  @spec generate_interest(map() | keyword(), keyword()) ::
          {:ok, binary(), report()} | {:error, [Error.t()]}
  def generate_interest(params, opts \\ []) do
    generate(params, Keyword.put_new(opts, :default_transaction_code, "Z4"))
  end

  @doc """
  Builds and encodes a share redemption / buyback payout run (default transaction
  code `"99"`).
  """
  @spec generate_redemption(map() | keyword(), keyword()) ::
          {:ok, binary(), report()} | {:error, [Error.t()]}
  def generate_redemption(params, opts \\ []) do
    generate(params, Keyword.put_new(opts, :default_transaction_code, "99"))
  end

  @doc """
  Formats a non-negative integer amount in pence as an exact GBP string without
  floating-point arithmetic (e.g. `125_050` → `"£1,250.50"`).

  ## Examples

      iex> Bacs18.Dividend.format_pence(0)
      "£0.00"

      iex> Bacs18.Dividend.format_pence(5)
      "£0.05"

      iex> Bacs18.Dividend.format_pence(12_345_678)
      "£123,456.78"
  """
  @spec format_pence(non_neg_integer()) :: String.t()
  def format_pence(pence) when is_integer(pence) and pence >= 0 do
    pounds = div(pence, 100)
    rem_pence = rem(pence, 100)

    pounds_str =
      pounds
      |> Integer.to_string()
      |> add_thousands_separators()

    pence_str = String.pad_leading(Integer.to_string(rem_pence), 2, "0")
    "£#{pounds_str}.#{pence_str}"
  end

  defp add_thousands_separators(str) do
    str
    |> String.reverse()
    |> chunk_threes([])
    |> Enum.join(",")
  end

  defp chunk_threes(<<a, b, c, rest::binary>>, acc) when rest != <<>> do
    chunk_threes(rest, [<<c, b, a>> | acc])
  end

  defp chunk_threes(rest, acc), do: [String.reverse(rest) | acc]

  # --- Header validation ---

  defp validate_header_params(params, sanitise?, normalise_accounts?, _opts) do
    sun = Map.get(params, :sun)
    serial = Map.get(params, :serial_number)
    raw_orig_name = Map.get(params, :originator_name)
    raw_acct_name = Map.get(params, :originator_account_name, raw_orig_name)
    proc_date = Map.get(params, :processing_date)
    creation_date = Map.get(params, :creation_date, Date.utc_today())

    errors =
      []
      |> check_sun(sun)
      |> check_serial(serial)
      |> check_required_date(creation_date, :creation_date)
      |> check_optional_date(proc_date, :processing_date)

    {norm_orig, errors} =
      check_originating_account(params, normalise_accounts?, errors)

    {orig_name, errors} =
      validate_narrative(raw_orig_name, :originator_name, 18, sanitise?, errors)

    {acct_name, errors} =
      validate_narrative(raw_acct_name, :originator_account_name, 18, sanitise?, errors)

    finalize_header_cfg(params, norm_orig, orig_name, acct_name, creation_date, proc_date, errors)
  end

  defp check_sun(errors, sun) when is_binary(sun) and byte_size(sun) == 6 do
    if Charset.digits?(sun), do: errors, else: [invalid_sun_error(sun) | errors]
  end

  defp check_sun(errors, sun), do: [invalid_sun_error(sun) | errors]

  defp invalid_sun_error(sun) do
    Error.new(:invalid_field, ":sun must be a 6-digit Service User Number",
      record_type: :dividend,
      field: :sun,
      value: sun
    )
  end

  defp check_serial(errors, serial) when is_binary(serial) and byte_size(serial) in 1..6 do
    if Charset.valid?(serial) and not Charset.all_spaces?(serial) and
         not Charset.all_zeros?(serial) do
      errors
    else
      [invalid_serial_error(serial) | errors]
    end
  end

  defp check_serial(errors, serial), do: [invalid_serial_error(serial) | errors]

  defp invalid_serial_error(serial) do
    Error.new(:invalid_field, ":serial_number must be 1–6 valid non-zero Bacs characters",
      record_type: :dividend,
      field: :serial_number,
      value: serial
    )
  end

  defp check_required_date(errors, %Date{}, _field), do: errors

  defp check_required_date(errors, val, field) do
    [
      Error.new(:invalid_date, ":#{field} must be a %Date{}",
        record_type: :dividend,
        field: field,
        value: val
      )
      | errors
    ]
  end

  defp check_optional_date(errors, nil, _field), do: errors
  defp check_optional_date(errors, %Date{}, _field), do: errors

  defp check_optional_date(errors, val, field) do
    [
      Error.new(:invalid_date, ":#{field} must be a %Date{} or nil",
        record_type: :dividend,
        field: field,
        value: val
      )
      | errors
    ]
  end

  defp check_originating_account(params, normalise_accounts?, errors) do
    orig_sc = Map.get(params, :originating_sort_code)
    orig_acct = Map.get(params, :originating_account_number)
    orig_bank = Map.get(params, :originating_bank)

    case normalise_pair(orig_sc, orig_acct, orig_bank, normalise_accounts?, :originating) do
      {:ok, pair} -> {pair, errors}
      {:error, err} -> {nil, [err | errors]}
    end
  end

  defp finalize_header_cfg(params, {norm_sc, norm_acct}, orig_name, acct_name, created, proc, []) do
    sun = Map.fetch!(params, :sun)

    {:ok,
     %{
       sun: sun,
       serial_number: Map.fetch!(params, :serial_number),
       originating_sort_code: norm_sc,
       originating_account_number: norm_acct,
       originator_name: orig_name,
       originator_account_name: acct_name,
       processing_date: proc,
       creation_date: created,
       expiration_date: Map.get(params, :expiration_date),
       file_number: Map.get(params, :file_number, 1),
       sequence_number: Map.get(params, :sequence_number, 1),
       system_code: Map.get(params, :system_code, "BACS18"),
       audit_print_id: Map.get(params, :audit_print_id, ""),
       work_code: Map.get(params, :work_code),
       file_identifier: Map.get(params, :file_identifier) || HDR1.default_file_identifier(sun)
     }}
  end

  defp finalize_header_cfg(_params, _orig, _on, _an, _created, _proc, errors) do
    {:error, Enum.reverse(errors)}
  end

  defp fetch_payouts(params) do
    case Map.get(params, :payouts) do
      payouts when is_list(payouts) and payouts != [] ->
        {:ok, payouts}

      [] ->
        {:error,
         Error.new(:invalid_field, ":payouts must contain at least one payout instruction",
           record_type: :dividend,
           field: :payouts
         )}

      other ->
        {:error,
         Error.new(:invalid_field, ":payouts must be a non-empty list",
           record_type: :dividend,
           field: :payouts,
           value: other
         )}
    end
  end

  defp resolve_record_length(params, payouts) do
    case Map.get(params, :record_length) do
      len when len in [100, 106] ->
        len

      nil ->
        has_row_dates? =
          Enum.any?(payouts, fn p ->
            map = to_map(p)
            is_map(map) and Map.get(map, :processing_date) != nil
          end)

        if has_row_dates?, do: 106, else: 100
    end
  end

  defp validate_run_dates(nil, _payouts, 100) do
    {:error,
     Error.new(
       :invalid_date,
       ":processing_date is required for single-day (100-byte) payout runs",
       record_type: :dividend,
       field: :processing_date
     )}
  end

  defp validate_run_dates(_proc_date, _payouts, _len), do: :ok

  # --- Payout construction & modulus validation ---

  defp build_and_validate_payouts(payouts, run_cfg, opts) do
    orig_errors = maybe_check_originating_account(run_cfg, opts)

    {indexed_records_rev, norm_count, row_errors_rev} =
      payouts
      |> Enum.with_index(1)
      |> Enum.reduce({[], 0, Enum.reverse(orig_errors)}, &reduce_payout(&1, &2, run_cfg))

    indexed_records = Enum.reverse(indexed_records_rev)
    records = Enum.map(indexed_records, &elem(&1, 0))
    row_errors = Enum.reverse(row_errors_rev)

    finalize_payout_validation(records, indexed_records, norm_count, row_errors, run_cfg, opts)
  end

  defp maybe_check_originating_account(
         %{modulus_check?: true, check_orig?: true, header: header},
         opts
       ) do
    orig_opts =
      opts
      |> Keyword.take([:table, :allow_unchecked, :allow_foreign_currency])
      |> Keyword.merge(normalise: false, strip_formatting: false, field_prefix: :originating)

    case BankValidator.check_account(
           header.originating_sort_code,
           header.originating_account_number,
           orig_opts
         ) do
      {:ok, _} -> []
      {:error, err} -> [Error.put_context(err, record_type: :dividend)]
    end
  end

  defp maybe_check_originating_account(_run_cfg, _opts), do: []

  defp reduce_payout({raw_payout, idx}, {recs, nc, errs}, run_cfg) do
    case build_single_payout(raw_payout, idx, run_cfg) do
      {:ok, record, true} -> {[{record, idx} | recs], nc + 1, errs}
      {:ok, record, false} -> {[{record, idx} | recs], nc, errs}
      {:error, row_errs} -> {recs, nc, Enum.reverse(row_errs) ++ errs}
    end
  end

  defp finalize_payout_validation(
         records,
         _indexed,
         norm_count,
         [],
         %{modulus_check?: false},
         _o
       ),
       do: {:ok, records, norm_count, nil}

  defp finalize_payout_validation(_records, _indexed, _nc, errs, %{modulus_check?: false}, _opts),
    do: {:error, errs}

  defp finalize_payout_validation(records, indexed, norm_count, row_errors, run_cfg, opts) do
    index_map =
      indexed |> Enum.with_index(1) |> Map.new(fn {{_, orig_i}, pos} -> {pos, orig_i} end)

    mod_opts =
      opts
      |> Keyword.take([:table, :allow_unchecked, :allow_foreign_currency, :max_errors])
      |> Keyword.merge(
        normalise: false,
        strip_formatting: false,
        check_originating: false,
        include_results: Keyword.get(opts, :include_modcheck_results, false)
      )

    case BankValidator.validate_records(records, mod_opts) do
      {:ok, mod_report} when row_errors == [] ->
        orig_count = if run_cfg.check_orig?, do: 1, else: 0
        {:ok, records, norm_count, %{mod_report | originating_checked_count: orig_count}}

      {:ok, _} ->
        {:error, row_errors}

      {:error, mod_errs} ->
        {:error, row_errors ++ remap_record_indices(mod_errs, index_map)}
    end
  end

  defp remap_record_indices(errors, index_map) do
    Enum.map(errors, fn %Error{record_index: pos} = err ->
      %Error{err | record_index: Map.get(index_map, pos, pos)}
    end)
  end

  defp build_single_payout(raw, idx, run_cfg) do
    case to_map(raw) do
      nil ->
        {:error,
         [
           Error.new(:invalid_format, "payout #{idx} must be a map or keyword list",
             record_type: :record,
             record_index: idx,
             value: raw
           )
         ]}

      payout ->
        parse_payout_map(payout, idx, run_cfg)
    end
  end

  defp parse_payout_map(payout, idx, run_cfg) do
    {tx_code, errs} =
      check_row_tx_code(Map.get(payout, :transaction_code, run_cfg.default_tx), idx, [])

    {norm_pair, normalised?, errs} =
      check_row_account(payout, run_cfg.normalise_accounts?, idx, errs)

    amount = Map.get(payout, :amount)
    errs = validate_positive_amount(amount, idx, errs)

    {name, errs} =
      validate_narrative(
        Map.get(payout, :name),
        :destination_name,
        18,
        run_cfg.sanitise?,
        errs,
        idx
      )

    {ref, errs} =
      validate_narrative(
        Map.get(payout, :reference),
        :reference,
        18,
        run_cfg.sanitise?,
        errs,
        idx
      )

    errs = validate_not_contra_ref(ref, idx, errs)

    {effective_date, errs} =
      resolve_row_date(
        Map.get(payout, :processing_date),
        run_cfg.header.processing_date,
        run_cfg.record_length,
        idx,
        errs
      )

    case errs do
      [] ->
        {dest_sc, dest_acct} = norm_pair
        header = run_cfg.header

        record = %Record{
          destination_sort_code: dest_sc,
          destination_account_number: dest_acct,
          account_type: Map.get(payout, :account_type, "0"),
          transaction_code: tx_code,
          originating_sort_code: header.originating_sort_code,
          originating_account_number: header.originating_account_number,
          free_format: Map.get(payout, :free_format, "    "),
          amount: amount,
          originator_name: header.originator_name,
          reference: ref,
          destination_name: name,
          processing_date: effective_date
        }

        {:ok, record, normalised?}

      list ->
        {:error, Enum.reverse(list)}
    end
  end

  defp check_row_tx_code(row_tx, idx, errs) do
    case resolve_credit_code(row_tx) do
      {:ok, code} -> {code, errs}
      {:error, err} -> {nil, [Error.put_context(err, record_index: idx) | errs]}
    end
  end

  defp check_row_account(payout, normalise_accounts?, idx, errs) do
    raw_sc = Map.get(payout, :sort_code)
    raw_acct = Map.get(payout, :account_number)
    bank = Map.get(payout, :bank)

    case normalise_pair(raw_sc, raw_acct, bank, normalise_accounts?, :destination) do
      {:ok, {nsc, nacct}} ->
        {{nsc, nacct}, account_changed?(raw_sc, raw_acct, nsc, nacct), errs}

      {:error, err} ->
        {nil, false, [Error.put_context(err, record_index: idx) | errs]}
    end
  end

  defp account_changed?(raw_sc, raw_acct, nsc, nacct)
       when is_binary(raw_sc) and is_binary(raw_acct) do
    strip_basic(raw_sc) != nsc or strip_basic(raw_acct) != nacct
  end

  defp account_changed?(_, _, _, _), do: false

  defp assemble_submission(
         header_cfg,
         records,
         %{record_length: record_length, contra_mode: contra_mode, line_ending: line_ending},
         opts
       ) do
    vol1 = %VOL1{
      serial_number: header_cfg.serial_number,
      sun: header_cfg.sun
    }

    hdr1 = %HDR1{
      label_id: :hdr1,
      file_identifier: header_cfg.file_identifier,
      file_set_id: header_cfg.serial_number,
      section_number: 1,
      sequence_number: header_cfg.sequence_number,
      creation_date: header_cfg.creation_date,
      expiration_date: header_cfg.expiration_date,
      system_code: header_cfg.system_code
    }

    hdr2 = HDR2.for_record_length(record_length)

    default_work_code = if record_length == 106, do: "4 MULTI", else: "1 DAILY"

    uhl1 = %UHL1{
      processing_date: header_cfg.processing_date,
      work_code: header_cfg.work_code || default_work_code,
      file_number: header_cfg.file_number,
      audit_print_id: header_cfg.audit_print_id
    }

    file = %BacsFile{
      hdr1: hdr1,
      hdr2: hdr2,
      uhl1: uhl1,
      records: records
    }

    submission = %Submission{
      vol1: vol1,
      files: [file],
      line_ending: line_ending
    }

    prep_opts =
      opts
      |> Keyword.take([:block_count, :contra_reference, :contra_free_format, :explicit_zero_ddi])
      |> Keyword.merge(
        contra: contra_mode,
        contra_account_name: header_cfg.originator_account_name,
        recalculate_trailers: true
      )

    Generator.prepare(submission, prep_opts)
  end

  defp resolve_credit_code(code_or_kind) do
    with {:ok, code} <- TransactionCode.normalise(code_or_kind) do
      if code in @allowed_credit_codes do
        {:ok, code}
      else
        {:error,
         Error.new(
           :invalid_transaction_code,
           "dividend/payout run only supports credit transaction codes (Z5, Z4, 99), got #{inspect(code)}",
           record_type: :dividend,
           field: :transaction_code,
           value: code
         )}
      end
    end
  end

  defp normalise_pair(sc, acct, bank, normalise_accounts?, prefix) do
    mod_opts = [
      normalise: normalise_accounts?,
      strip_formatting: true,
      field_prefix: prefix
    ]

    mod_opts = if bank, do: Keyword.put(mod_opts, :bank, bank), else: mod_opts
    BankValidator.normalise_account(sc, acct, mod_opts)
  end

  defp strip_basic(bin) do
    bin
    |> String.replace("-", "")
    |> String.replace(" ", "")
    |> String.replace("\t", "")
  end

  defp validate_positive_amount(amount, idx, errs) do
    max = Record.max_amount()

    cond do
      is_integer(amount) and amount >= 1 and amount <= max ->
        errs

      is_integer(amount) and amount > max ->
        [
          Error.new(
            :overflow,
            "payout #{idx} amount #{amount}p exceeds maximum 11-digit record limit (#{max}p)",
            record_type: :record,
            record_index: idx,
            field: :amount,
            value: amount
          )
          | errs
        ]

      true ->
        [
          Error.new(
            :invalid_amount,
            "payout #{idx} :amount must be a positive integer in pence",
            record_type: :record,
            record_index: idx,
            field: :amount,
            value: amount
          )
          | errs
        ]
    end
  end

  defp validate_narrative(raw, field, max_len, sanitise?, errs, idx \\ nil)

  defp validate_narrative(raw, field, max_len, sanitise?, errs, idx)
       when is_binary(raw) do
    value = if sanitise?, do: Charset.sanitise(raw, max_length: max_len), else: raw
    ctx = [record_type: if(idx, do: :record, else: :dividend), field: field, record_index: idx]

    cond do
      Charset.all_spaces?(value) ->
        {value, [Error.new(:invalid_field, "#{field} cannot be blank", ctx) | errs]}

      byte_size(value) > max_len ->
        {value,
         [
           Error.new(
             :invalid_length,
             "#{field} exceeds #{max_len} bytes (pass sanitise: true to truncate/normalise)",
             Keyword.put(ctx, :value, raw)
           )
           | errs
         ]}

      not Charset.valid?(value) ->
        {value,
         [
           Error.new(
             :invalid_charset,
             "#{field} contains characters outside the Bacs Standard 18 charset (pass sanitise: true to normalise)",
             Keyword.put(ctx, :value, raw)
           )
           | errs
         ]}

      true ->
        {value, errs}
    end
  end

  defp validate_narrative(other, field, _max_len, _sanitise?, errs, idx) do
    ctx = [
      record_type: if(idx, do: :record, else: :dividend),
      field: field,
      record_index: idx,
      value: other
    ]

    {"", [Error.new(:invalid_field, "#{field} must be a binary string", ctx) | errs]}
  end

  defp validate_not_contra_ref(ref, idx, errs) when is_binary(ref) do
    if ref == "CONTRA" or String.starts_with?(ref, "CONTRA ") do
      [
        Error.new(
          :invalid_field,
          "payout #{idx} reference cannot be 'CONTRA' (reserved for balancing contra records)",
          record_type: :record,
          record_index: idx,
          field: :reference,
          value: ref
        )
        | errs
      ]
    else
      errs
    end
  end

  defp resolve_row_date(nil, _default_date, 100, _idx, errs), do: {nil, errs}

  defp resolve_row_date(%Date{} = date, _default_date, 100, idx, errs) do
    {nil,
     [
       Error.new(
         :invalid_field,
         "payout #{idx} specifies :processing_date on a 100-byte single-day file",
         record_type: :record,
         record_index: idx,
         field: :processing_date,
         value: date
       )
       | errs
     ]}
  end

  defp resolve_row_date(nil, %Date{} = default_date, 106, _idx, errs), do: {default_date, errs}
  defp resolve_row_date(%Date{} = date, _default_date, 106, _idx, errs), do: {date, errs}

  defp resolve_row_date(nil, nil, 106, idx, errs) do
    {nil,
     [
       Error.new(
         :invalid_date,
         "payout #{idx} requires :processing_date when run-level :processing_date is omitted",
         record_type: :record,
         record_index: idx,
         field: :processing_date
       )
       | errs
     ]}
  end

  defp resolve_row_date(other, _default_date, _len, idx, errs) do
    {nil,
     [
       Error.new(:invalid_date, "payout #{idx} :processing_date must be a %Date{}",
         record_type: :record,
         record_index: idx,
         field: :processing_date,
         value: other
       )
       | errs
     ]}
  end

  defp to_map(map) when is_map(map) and not is_struct(map), do: map

  defp to_map(list) when is_list(list),
    do: if(Keyword.keyword?(list), do: Map.new(list), else: nil)

  defp to_map(_), do: nil
end
