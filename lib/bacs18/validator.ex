defmodule Bacs18.Validator do
  @moduledoc """
  Cross-record structural and accounting reconciliation for Bacs Standard 18
  submissions and logical files.

  Checks:
    * Non-empty submission (`files != []`)
    * `VOL1.serial_number` matches every file's `HDR1.file_set_id`
    * Sequential `HDR1.sequence_number` across files (`1..N`)
    * `HDR1.block_count == 0`
    * `HDR1` ↔ `EOF1` and `HDR2` ↔ `EOF2` header/trailer mirroring
    * `EOF1.block_count` matches `0` or exact `HDR2` block count (`:strict` requires exact)
    * Single-day (`100`) vs multi-day (`106`) processing date consistency
    * `UTL1` monetary totals (`debit_total`, `credit_total`), item counts (`debit_count`,
      `credit_count`), and AUDDIS `ddi_count` against actual records
    * Optional double-entry balance enforcement (`require_balanced: true`)
    * Optional non-zero payment enforcement (`reject_zero_payments: true`)
  """

  alias Bacs18.Error
  alias Bacs18.File, as: BacsFile
  alias Bacs18.Labels.{HDR1, HDR2, UHL1, UTL1, VOL1}
  alias Bacs18.{Record, Submission, TransactionCode}

  @default_max_errors 1_000

  @type option ::
          {:strict, boolean()}
          | {:require_balanced, boolean()}
          | {:check_sequence, boolean()}
          | {:check_block_count, :lenient | :strict | :ignore}
          | {:reject_zero_payments, boolean()}
          | {:max_errors, pos_integer() | :infinity}

  @hdr1_mirror_fields [
    :file_identifier,
    :file_set_id,
    :section_number,
    :sequence_number,
    :generation_number,
    :generation_version,
    :creation_date,
    :expiration_date,
    :accessibility,
    :system_code
  ]

  @hdr2_mirror_fields [
    :record_format,
    :block_length,
    :record_length,
    :buffer_offset
  ]

  @doc """
  Validates a `%Bacs18.Submission{}` or `%Bacs18.File{}`, returning `:ok` or
  `{:error, [%Bacs18.Error{}, ...]}`.
  """
  @spec validate(Submission.t() | BacsFile.t(), [option()]) :: :ok | {:error, [Error.t()]}
  def validate(target, opts \\ []) when is_list(opts) do
    max_errors = Keyword.get(opts, :max_errors, @default_max_errors)

    errors =
      case target do
        %Submission{} = sub -> validate_submission(sub, opts)
        %BacsFile{} = file -> validate_file(file, nil, nil, opts)
      end

    case take_errors(errors, max_errors) do
      [] -> :ok
      list -> {:error, list}
    end
  end

  defp validate_submission(%Submission{files: []}, _opts) do
    [
      Error.new(:empty_submission, "submission must contain at least one logical file",
        record_type: :submission
      )
    ]
  end

  defp validate_submission(%Submission{vol1: %VOL1{} = vol1, files: files}, opts) do
    files
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {file, seq} ->
      validate_file(file, vol1, seq, opts)
    end)
  end

  defp validate_file(%BacsFile{} = file, vol1, expected_seq, opts) do
    strict? = Keyword.get(opts, :strict, true)
    check_seq? = Keyword.get(opts, :check_sequence, strict?)
    check_block = Keyword.get(opts, :check_block_count, :lenient)
    require_balanced? = Keyword.get(opts, :require_balanced, false)
    reject_zero? = Keyword.get(opts, :reject_zero_payments, false)
    totals = BacsFile.compute_totals(file)

    []
    |> check_vol1_file_set(vol1, file.hdr1)
    |> check_sequence(expected_seq, file.hdr1, check_seq?)
    |> check_hdr1_block_count(file.hdr1)
    |> check_eof1_mirror(file.hdr1, file.eof1)
    |> check_eof1_block_count(file.hdr2, file.eof1, totals.total_records, check_block)
    |> check_eof2_mirror(file.hdr2, file.eof2)
    |> check_processing_dates(file.hdr2, file.uhl1, file.records, strict?)
    |> check_zero_payments(file.records, reject_zero?)
    |> check_utl1_totals(file.utl1, totals)
    |> check_balance(totals, require_balanced?)
    |> Enum.reverse()
  end

  defp check_vol1_file_set(acc, nil, _hdr1), do: acc

  defp check_vol1_file_set(acc, %VOL1{serial_number: serial}, %HDR1{file_set_id: set_id})
       when serial == set_id,
       do: acc

  defp check_vol1_file_set(acc, %VOL1{serial_number: serial}, %HDR1{file_set_id: set_id}) do
    [
      Error.new(
        :header_trailer_mismatch,
        "HDR1 file_set_id #{inspect(set_id)} does not match VOL1 serial_number #{inspect(serial)}",
        record_type: :hdr1,
        field: :file_set_id,
        value: set_id,
        details: %{expected: serial, actual: set_id}
      )
      | acc
    ]
  end

  defp check_sequence(acc, _expected, _hdr1, false), do: acc
  defp check_sequence(acc, nil, _hdr1, _), do: acc

  defp check_sequence(acc, expected, %HDR1{sequence_number: actual}, true)
       when expected == actual,
       do: acc

  defp check_sequence(acc, expected, %HDR1{sequence_number: actual}, true) do
    [
      Error.new(
        :invalid_field,
        "HDR1 sequence_number #{actual} does not match expected file position #{expected}",
        record_type: :hdr1,
        field: :sequence_number,
        value: actual,
        details: %{expected: expected, actual: actual}
      )
      | acc
    ]
  end

  defp check_hdr1_block_count(acc, %HDR1{block_count: 0}), do: acc

  defp check_hdr1_block_count(acc, %HDR1{block_count: count}) do
    [
      Error.new(
        :invalid_field,
        "HDR1 block_count must be 0, got #{count}",
        record_type: :hdr1,
        field: :block_count,
        value: count
      )
      | acc
    ]
  end

  defp check_eof1_mirror(acc, _hdr1, nil) do
    [
      Error.new(:missing_label, "missing EOF1 trailer label", record_type: :eof1)
      | acc
    ]
  end

  defp check_eof1_mirror(acc, %HDR1{} = hdr1, %HDR1{} = eof1) do
    Enum.reduce(@hdr1_mirror_fields, acc, fn field, errs ->
      expected = Map.fetch!(hdr1, field)
      actual = Map.fetch!(eof1, field)

      if expected == actual do
        errs
      else
        [
          Error.new(
            :header_trailer_mismatch,
            "EOF1 #{field} (#{inspect(actual)}) does not match HDR1 (#{inspect(expected)})",
            record_type: :eof1,
            field: field,
            value: actual,
            details: %{expected: expected, actual: actual}
          )
          | errs
        ]
      end
    end)
  end

  defp check_eof1_block_count(acc, _hdr2, nil, _count, _mode), do: acc
  defp check_eof1_block_count(acc, _hdr2, _eof1, _count, :ignore), do: acc

  defp check_eof1_block_count(acc, %HDR2{} = hdr2, %HDR1{block_count: actual}, record_count, mode) do
    expected = HDR2.block_count_for(hdr2, record_count)

    valid? =
      case mode do
        :strict -> actual == expected
        :lenient -> actual == expected or actual == 0
      end

    if valid? do
      acc
    else
      [
        Error.new(
          :block_count_mismatch,
          "EOF1 block_count #{actual} does not match expected #{expected} for #{record_count} records",
          record_type: :eof1,
          field: :block_count,
          value: actual,
          details: %{expected: expected, actual: actual, record_count: record_count}
        )
        | acc
      ]
    end
  end

  defp check_eof2_mirror(acc, _hdr2, nil) do
    [
      Error.new(:missing_label, "missing EOF2 trailer label", record_type: :eof2)
      | acc
    ]
  end

  defp check_eof2_mirror(acc, %HDR2{} = hdr2, %HDR2{} = eof2) do
    Enum.reduce(@hdr2_mirror_fields, acc, fn field, errs ->
      expected = Map.fetch!(hdr2, field)
      actual = Map.fetch!(eof2, field)

      if expected == actual do
        errs
      else
        [
          Error.new(
            :header_trailer_mismatch,
            "EOF2 #{field} (#{inspect(actual)}) does not match HDR2 (#{inspect(expected)})",
            record_type: :eof2,
            field: field,
            value: actual,
            details: %{expected: expected, actual: actual}
          )
          | errs
        ]
      end
    end)
  end

  defp check_processing_dates(acc, %HDR2{record_length: 100}, %UHL1{} = uhl1, records, strict?) do
    acc =
      if strict? and is_nil(uhl1.processing_date) do
        [
          Error.new(
            :invalid_date,
            "UHL1 processing_date is required for 100-byte single-day files",
            record_type: :uhl1,
            field: :processing_date
          )
          | acc
        ]
      else
        acc
      end

    records
    |> Enum.with_index(1)
    |> Enum.reduce(acc, fn {rec, idx}, errs ->
      if rec.processing_date != nil do
        [
          Error.new(
            :invalid_field,
            "100-byte record cannot contain a per-record processing_date",
            record_type: :record,
            record_index: idx,
            field: :processing_date,
            value: rec.processing_date
          )
          | errs
        ]
      else
        errs
      end
    end)
  end

  defp check_processing_dates(
         acc,
         %HDR2{record_length: 106},
         %UHL1{processing_date: nil},
         records,
         true
       ) do
    records
    |> Enum.with_index(1)
    |> Enum.reduce(acc, &check_multiday_record_date/2)
  end

  defp check_processing_dates(acc, %HDR2{record_length: 106}, _uhl1, _records, _strict?), do: acc

  defp check_multiday_record_date({rec, idx}, errs) do
    if is_nil(rec.processing_date) and not TransactionCode.auddis?(rec.transaction_code) do
      [
        Error.new(
          :invalid_date,
          "106-byte multi-day record requires processing_date when UHL1 processing_date is blank",
          record_type: :record,
          record_index: idx,
          field: :processing_date
        )
        | errs
      ]
    else
      errs
    end
  end

  defp check_zero_payments(acc, _records, false), do: acc

  defp check_zero_payments(acc, records, true) do
    records
    |> Enum.with_index(1)
    |> Enum.reduce(acc, fn {%Record{} = rec, idx}, errs ->
      if rec.amount == 0 and not TransactionCode.auddis?(rec.transaction_code) do
        [
          Error.new(
            :invalid_amount,
            "payment record #{idx} (#{rec.transaction_code}) must have a positive amount in pence",
            record_type: :record,
            record_index: idx,
            field: :amount,
            value: 0
          )
          | errs
        ]
      else
        errs
      end
    end)
  end

  defp check_utl1_totals(acc, nil, _totals) do
    [Error.new(:missing_label, "missing UTL1 trailer label", record_type: :utl1) | acc]
  end

  defp check_utl1_totals(acc, %UTL1{} = utl1, totals) do
    acc
    |> check_metric(
      :total_mismatch,
      :debit_total,
      totals.debit_total,
      utl1.debit_total,
      "debit monetary total"
    )
    |> check_metric(
      :total_mismatch,
      :credit_total,
      totals.credit_total,
      utl1.credit_total,
      "credit monetary total"
    )
    |> check_metric(
      :count_mismatch,
      :debit_count,
      totals.debit_count,
      utl1.debit_count,
      "debit item count"
    )
    |> check_metric(
      :count_mismatch,
      :credit_count,
      totals.credit_count,
      utl1.credit_count,
      "credit item count"
    )
    |> check_ddi_count(utl1.ddi_count, totals.ddi_count)
  end

  defp check_metric(acc, _reason, _field, expected, actual, _label) when expected == actual,
    do: acc

  defp check_metric(acc, reason, field, expected, actual, label) do
    [
      Error.new(
        reason,
        "UTL1 #{label} (#{actual}) does not match computed value (#{expected})",
        record_type: :utl1,
        field: field,
        value: actual,
        details: %{expected: expected, actual: actual}
      )
      | acc
    ]
  end

  defp check_ddi_count(acc, nil, 0), do: acc
  defp check_ddi_count(acc, actual, expected) when actual == expected, do: acc

  defp check_ddi_count(acc, actual, expected) do
    [
      Error.new(
        :count_mismatch,
        "UTL1 DDI count (#{inspect(actual)}) does not match computed count (#{expected})",
        record_type: :utl1,
        field: :ddi_count,
        value: actual,
        details: %{expected: expected, actual: actual}
      )
      | acc
    ]
  end

  defp check_balance(acc, _totals, false), do: acc
  defp check_balance(acc, %{balanced?: true}, true), do: acc

  defp check_balance(acc, %{debit_total: debits, credit_total: credits}, true) do
    [
      Error.new(
        :unbalanced_file,
        "file is unbalanced: debit_total (#{debits}p) != credit_total (#{credits}p)",
        record_type: :file,
        details: %{
          debit_total: debits,
          credit_total: credits,
          difference: abs(credits - debits)
        }
      )
      | acc
    ]
  end

  defp take_errors(errors, :infinity), do: errors
  defp take_errors(errors, max) when is_integer(max) and max > 0, do: Enum.take(errors, max)
end
