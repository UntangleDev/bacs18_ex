defmodule Bacs18.Record do
  @moduledoc """
  100-byte (single-day) or 106-byte (multi-day) Bacs Standard 18 data record.

  Represents Direct Credits (`99`, `Z4`, `Z5`), Direct Debits (`01`, `17`, `18`,
  `19`), AUDDIS mandate instructions (`0N`, `0C`, `0S`), and balancing `CONTRA`
  entries.

  ## Wire Layout (1-based byte positions)

    * `1–6` (6): Destination sorting code (6 ASCII digits, no hyphens)
    * `7–14` (8): Destination account number (8 ASCII digits)
    * `15` (1): Account type indicator (`"0"` standard, or `"1"`–`"5"` / `" "`)
    * `16–17` (2): Transaction code (`"99"`, `"Z5"`, `"Z4"`, `"01"`, `"17"`, `"18"`, `"19"`, `"0N"`, `"0C"`, `"0S"`)
    * `18–23` (6): Originating sorting code (6 ASCII digits)
    * `24–31` (8): Originating account number (8 ASCII digits)
    * `32–35` (4): Free format / reserved (4 valid Bacs chars; default `"    "`, also `"0000"` or RTI hash)
    * `36–46` (11): Amount in pence (unsigned, zero-padded; max `99_999_999_999` = £999,999,999.99)
    * `47–64` (18): Service user / originator name (left-justified, space-padded)
    * `65–82` (18): Service user reference (left-justified, space-padded; `"CONTRA"` for contra entries)
    * `83–100` (18): Destination account name (left-justified, space-padded)
    * `101–106` (6, optional): Processing date (`bYYDDD`) for 106-byte multi-day records
  """

  alias Bacs18.{Charset, Error, JulianDate, TransactionCode}

  @max_amount 99_999_999_999
  @valid_account_types ["0", "1", "2", "3", "4", "5", " "]

  @type t :: %__MODULE__{
          destination_sort_code: String.t(),
          destination_account_number: String.t(),
          account_type: String.t(),
          transaction_code: TransactionCode.code(),
          originating_sort_code: String.t(),
          originating_account_number: String.t(),
          free_format: String.t(),
          amount: non_neg_integer(),
          originator_name: String.t(),
          reference: String.t(),
          destination_name: String.t(),
          processing_date: Date.t() | nil
        }

  @enforce_keys [
    :destination_sort_code,
    :destination_account_number,
    :transaction_code,
    :originating_sort_code,
    :originating_account_number,
    :amount,
    :originator_name,
    :reference,
    :destination_name
  ]
  defstruct [
    :destination_sort_code,
    :destination_account_number,
    :transaction_code,
    :originating_sort_code,
    :originating_account_number,
    :amount,
    :originator_name,
    :reference,
    :destination_name,
    :processing_date,
    account_type: "0",
    free_format: "    "
  ]

  @doc """
  Maximum single-record monetary value in pence (`99_999_999_999` = £999,999,999.99).
  """
  @spec max_amount() :: pos_integer()
  def max_amount, do: @max_amount

  @doc """
  Returns `true` if `record` is a Standard 18 balancing `CONTRA` record.

  A contra entry credits or debits the originating account itself (`destination`
  matches `originating`), uses code `"17"` (debit contra balancing credits) or
  `"99"` (credit contra balancing debits), and has reference `"CONTRA"` (or
  `"CONTRA "` followed by narrative).
  """
  @spec contra?(t()) :: boolean()
  def contra?(%__MODULE__{
        destination_sort_code: sc,
        originating_sort_code: sc,
        destination_account_number: acct,
        originating_account_number: acct,
        transaction_code: code,
        reference: ref
      })
      when code in ["17", "99"] and is_binary(ref) do
    ref == "CONTRA" or String.starts_with?(ref, "CONTRA ")
  end

  def contra?(_), do: false

  @doc """
  Returns the accounting direction (`:credit`, `:debit`, or `:auddis`) of the record.
  """
  @spec direction(t()) :: {:ok, TransactionCode.direction()} | {:error, Error.t()}
  def direction(%__MODULE__{transaction_code: code}), do: TransactionCode.direction(code)

  @doc """
  Constructs a balancing `CONTRA` record for an originating account and batch total.

  For a `:credit` payout batch (e.g. `Z5` dividends or `99` redemptions), emits a
  debit contra (`"17"`). For a `:debit` collection batch (`01`/`17`/`18`/`19`),
  emits a credit contra (`"99"`).

  ## Options

    * `:account_name` - destination account name (defaults to `originator_name`)
    * `:reference` - contra reference (defaults to `"CONTRA"`)
    * `:account_type` - single-character account type (defaults to `"0"`)
    * `:free_format` - 4-byte free format field (defaults to `"    "`)
    * `:processing_date` - `%Date{} | nil` (required for 106-byte multi-day records)
  """
  @spec build_contra(:credit | :debit, map(), keyword()) :: t()
  def build_contra(batch_direction, params, opts \\ [])
      when batch_direction in [:credit, :debit] and is_map(params) and is_list(opts) do
    sort_code = Map.fetch!(params, :sort_code)
    account_number = Map.fetch!(params, :account_number)
    amount = Map.fetch!(params, :amount)
    originator_name = Map.fetch!(params, :originator_name)

    %__MODULE__{
      destination_sort_code: sort_code,
      destination_account_number: account_number,
      account_type: Keyword.get(opts, :account_type, "0"),
      transaction_code: TransactionCode.contra_code_for(batch_direction),
      originating_sort_code: sort_code,
      originating_account_number: account_number,
      free_format: Keyword.get(opts, :free_format, "    "),
      amount: amount,
      originator_name: originator_name,
      reference: Keyword.get(opts, :reference, "CONTRA"),
      destination_name: Keyword.get(opts, :account_name, originator_name),
      processing_date: Keyword.get(opts, :processing_date)
    }
  end

  @doc """
  Parses a 100-byte or 106-byte Bacs Standard 18 data record using binary pattern
  matching.

  ## Options

    * `:record_length` (`100 | 106`) - enforces an exact expected byte length.
    * `:strict` (`boolean()`, default: `true`) - enforces AUDDIS zero amount and
      validates all narrative fields against the Bacs Standard 18 character set.
    * `:pivot` / `:century` - forwarded to `Bacs18.JulianDate.parse_optional/2` for
      106-byte records.
  """
  @spec parse(binary(), keyword()) :: {:ok, t()} | {:error, Error.t()}
  def parse(binary, opts \\ []) when is_list(opts) do
    expected_len = Keyword.get(opts, :record_length)

    cond do
      not is_binary(binary) ->
        {:error,
         Error.new(:invalid_format, "data record must be a binary",
           record_type: :record,
           value: binary
         )}

      expected_len != nil and byte_size(binary) != expected_len ->
        {:error,
         Error.new(
           :invalid_length,
           "expected #{expected_len}-byte data record, got #{byte_size(binary)} bytes",
           record_type: :record,
           value: binary
         )}

      byte_size(binary) == 100 ->
        parse_core(binary, nil, opts)

      byte_size(binary) == 106 ->
        <<core::binary-size(100), proc_date_raw::binary-size(6)>> = binary
        parse_core(core, proc_date_raw, opts)

      true ->
        {:error,
         Error.new(
           :invalid_length,
           "data record must be 100 or 106 bytes, got #{byte_size(binary)} bytes",
           record_type: :record,
           value: binary
         )}
    end
  end

  defp parse_core(
         <<dest_sc::binary-size(6), dest_acct::binary-size(8), account_type::binary-size(1),
           tx_code::binary-size(2), orig_sc::binary-size(6), orig_acct::binary-size(8),
           free_format::binary-size(4), amount_raw::binary-size(11),
           orig_name_raw::binary-size(18), ref_raw::binary-size(18),
           dest_name_raw::binary-size(18)>>,
         proc_date_raw,
         opts
       ) do
    strict? = Keyword.get(opts, :strict, true)
    date_opts = Keyword.take(opts, [:pivot, :century])

    with :ok <- validate_sort_code(dest_sc, :destination_sort_code),
         :ok <- validate_account_number(dest_acct, :destination_account_number),
         :ok <- validate_account_type(account_type),
         :ok <- validate_tx_code(tx_code),
         :ok <- validate_sort_code(orig_sc, :originating_sort_code),
         :ok <- validate_account_number(orig_acct, :originating_account_number),
         :ok <- validate_charset(free_format, :free_format, strict?),
         {:ok, amount} <- parse_amount(amount_raw),
         :ok <- validate_auddis_amount(tx_code, amount, strict?),
         :ok <- validate_charset(orig_name_raw, :originator_name, strict?),
         :ok <- validate_charset(ref_raw, :reference, strict?),
         :ok <- validate_charset(dest_name_raw, :destination_name, strict?),
         {:ok, processing_date} <- parse_processing_date(proc_date_raw, date_opts) do
      {:ok,
       %__MODULE__{
         destination_sort_code: dest_sc,
         destination_account_number: dest_acct,
         account_type: account_type,
         transaction_code: tx_code,
         originating_sort_code: orig_sc,
         originating_account_number: orig_acct,
         free_format: free_format,
         amount: amount,
         originator_name: Charset.trim_trailing_spaces(orig_name_raw),
         reference: Charset.trim_trailing_spaces(ref_raw),
         destination_name: Charset.trim_trailing_spaces(dest_name_raw),
         processing_date: processing_date
       }}
    end
  end

  @doc """
  Encodes a `%Bacs18.Record{}` into an exact 100-byte or 106-byte binary.

  ## Options

    * `:record_length` (`100 | 106`) - defaults to `106` when `processing_date`
      is set and `100` otherwise.
    * `:strict` (`boolean()`, default: `true`) - enforces AUDDIS zero amount and
      requires non-negative payment amounts.
  """
  @spec encode(t(), keyword()) :: {:ok, binary()} | {:error, Error.t()}
  def encode(%__MODULE__{} = record, opts \\ []) when is_list(opts) do
    strict? = Keyword.get(opts, :strict, true)

    record_length =
      Keyword.get_lazy(opts, :record_length, fn ->
        if record.processing_date, do: 106, else: 100
      end)

    with :ok <- validate_record_length(record_length),
         :ok <- validate_sort_code(record.destination_sort_code, :destination_sort_code),
         :ok <-
           validate_account_number(record.destination_account_number, :destination_account_number),
         :ok <- validate_account_type(record.account_type),
         :ok <- validate_tx_code(record.transaction_code),
         :ok <- validate_sort_code(record.originating_sort_code, :originating_sort_code),
         :ok <-
           validate_account_number(record.originating_account_number, :originating_account_number),
         {:ok, free_format} <- format_text(record.free_format, 4, :free_format),
         {:ok, amount_bin} <- format_amount(record.amount),
         :ok <- validate_auddis_amount(record.transaction_code, record.amount, strict?),
         {:ok, orig_name} <- format_text(record.originator_name, 18, :originator_name),
         {:ok, ref} <- format_text(record.reference, 18, :reference),
         {:ok, dest_name} <- format_text(record.destination_name, 18, :destination_name),
         {:ok, date_suffix} <- encode_date_suffix(record.processing_date, record_length) do
      core =
        <<record.destination_sort_code::binary-size(6),
          record.destination_account_number::binary-size(8), record.account_type::binary-size(1),
          record.transaction_code::binary-size(2), record.originating_sort_code::binary-size(6),
          record.originating_account_number::binary-size(8), free_format::binary-size(4),
          amount_bin::binary-size(11), orig_name::binary-size(18), ref::binary-size(18),
          dest_name::binary-size(18)>>

      {:ok,
       if(date_suffix == <<>>,
         do: core,
         else: <<core::binary-size(100), date_suffix::binary-size(6)>>
       )}
    end
  end

  defp validate_record_length(len) when len in [100, 106], do: :ok

  defp validate_record_length(other) do
    {:error,
     Error.new(:invalid_length, "record_length must be 100 or 106, got #{inspect(other)}",
       record_type: :record,
       value: other
     )}
  end

  defp validate_sort_code(sc, field) when is_binary(sc) do
    case Charset.format_digits(sc, 6) do
      {:ok, _} ->
        :ok

      {:error, _} ->
        {:error,
         Error.new(:invalid_sort_code, "#{field} must be exactly 6 ASCII digits",
           record_type: :record,
           field: field,
           value: sc
         )}
    end
  end

  defp validate_sort_code(other, field) do
    {:error,
     Error.new(:invalid_sort_code, "#{field} must be a 6-digit binary",
       record_type: :record,
       field: field,
       value: other
     )}
  end

  defp validate_account_number(acct, field) when is_binary(acct) do
    case Charset.format_digits(acct, 8) do
      {:ok, _} ->
        :ok

      {:error, _} ->
        {:error,
         Error.new(:invalid_account_number, "#{field} must be exactly 8 ASCII digits",
           record_type: :record,
           field: field,
           value: acct
         )}
    end
  end

  defp validate_account_number(other, field) do
    {:error,
     Error.new(:invalid_account_number, "#{field} must be an 8-digit binary",
       record_type: :record,
       field: field,
       value: other
     )}
  end

  defp validate_account_type(type) when type in @valid_account_types, do: :ok

  defp validate_account_type(other) do
    {:error,
     Error.new(:invalid_field, "account_type must be '0'..'5' or ' '",
       record_type: :record,
       field: :account_type,
       value: other
     )}
  end

  defp validate_tx_code(code) do
    if TransactionCode.valid?(code) do
      :ok
    else
      {:error,
       Error.new(:invalid_transaction_code, "unrecognised Bacs transaction code #{inspect(code)}",
         record_type: :record,
         field: :transaction_code,
         value: code
       )}
    end
  end

  defp parse_amount(raw) do
    case Charset.parse_uint(raw) do
      {:ok, amount} ->
        {:ok, amount}

      :error ->
        {:error,
         Error.new(:invalid_amount, "amount must contain exactly 11 ASCII digits",
           record_type: :record,
           field: :amount,
           value: raw
         )}
    end
  end

  defp format_amount(amount) do
    case Charset.format_uint(amount, 11) do
      {:ok, bin} ->
        {:ok, bin}

      {:error, :overflow} ->
        {:error,
         Error.new(
           :overflow,
           "amount #{amount} exceeds maximum 11-digit pence value (#{@max_amount})",
           record_type: :record,
           field: :amount,
           value: amount
         )}

      {:error, _} ->
        {:error,
         Error.new(:invalid_amount, "amount must be a non-negative integer in pence",
           record_type: :record,
           field: :amount,
           value: amount
         )}
    end
  end

  defp validate_auddis_amount(code, amount, true) do
    if TransactionCode.auddis?(code) and amount != 0 do
      {:error,
       Error.new(
         :invalid_amount,
         "AUDDIS instruction (#{code}) must have amount 0, got #{amount}",
         record_type: :record,
         field: :amount,
         value: amount
       )}
    else
      :ok
    end
  end

  defp validate_auddis_amount(_code, _amount, false), do: :ok

  defp validate_charset(_bin, _field, false), do: :ok

  defp validate_charset(bin, field, true) do
    if Charset.valid?(bin) do
      :ok
    else
      {:error,
       Error.new(:invalid_charset, "record #{field} contains invalid Bacs characters",
         record_type: :record,
         field: field,
         value: bin
       )}
    end
  end

  defp parse_processing_date(nil, _opts), do: {:ok, nil}

  defp parse_processing_date(raw, opts) do
    case JulianDate.parse_optional(raw, opts) do
      {:ok, date} ->
        {:ok, date}

      {:error, err} ->
        {:error, Error.put_context(err, record_type: :record, field: :processing_date)}
    end
  end

  defp encode_date_suffix(nil, 100), do: {:ok, <<>>}

  defp encode_date_suffix(%Date{} = date, 100) do
    {:error,
     Error.new(
       :invalid_field,
       "100-byte records cannot carry a per-record processing_date; use record_length: 106",
       record_type: :record,
       field: :processing_date,
       value: date
     )}
  end

  defp encode_date_suffix(date, 106) do
    case JulianDate.encode_optional(date) do
      {:ok, bin} ->
        {:ok, bin}

      {:error, err} ->
        {:error, Error.put_context(err, record_type: :record, field: :processing_date)}
    end
  end

  defp format_text(value, width, field) do
    case Charset.format_text(value, width) do
      {:ok, bin} ->
        {:ok, bin}

      {:error, :too_long} ->
        {:error,
         Error.new(:invalid_length, "record #{field} exceeds #{width} bytes",
           record_type: :record,
           field: field,
           value: value
         )}

      {:error, :invalid_charset} ->
        {:error,
         Error.new(:invalid_charset, "record #{field} contains invalid Bacs characters",
           record_type: :record,
           field: field,
           value: value
         )}

      {:error, :invalid_type} ->
        {:error,
         Error.new(:invalid_field, "record #{field} must be a binary",
           record_type: :record,
           field: field,
           value: value
         )}
    end
  end
end
