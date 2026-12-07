defmodule Bacs18.Generator do
  @moduledoc """
  IO-list encoder for UK Bacs Standard 18 (STD18) submission files.

  Supports:
    * Zero-copy iodata assembly (`generate_iodata/2`) and direct binary / disk output
    * Single-day (`100`-byte) and multi-day (`106`-byte) record layouts
    * Multi-file volumes (`VOL1` + multiple sequential `HDR1..UTL1` files)
    * Automatic balancing `CONTRA` generation (`contra: :auto`) grouped by
      `{originating_sort_code, originating_account_number, processing_date, direction}`,
      automatically splitting contras that exceed the 11-digit single-record limit
      (`£999,999,999.99`)
    * Automatic `EOF1`/`EOF2`/`UTL1` recalculation (`recalculate_trailers: true`)
    * Optional pre-flight Vocalink modulus checking (`modulus_check: true`) via `Modcheck`
    * Configurable wire delimiters (`:crlf`, `:lf`, or contiguous `:none`)
  """

  alias Bacs18.{BankValidator, Error}
  alias Bacs18.File, as: BacsFile
  alias Bacs18.Labels.{HDR1, HDR2, UHL1, UTL1, VOL1}
  alias Bacs18.{Record, Submission, TransactionCode}

  @type contra_mode :: :preserve | :auto | :none

  @type option ::
          {:line_ending, Submission.line_ending()}
          | {:trailing_newline, boolean()}
          | {:contra, contra_mode()}
          | {:contra_account_name, String.t() | nil}
          | {:contra_reference, String.t()}
          | {:contra_free_format, String.t()}
          | {:recalculate_trailers, boolean()}
          | {:block_count, :auto | :zero | non_neg_integer()}
          | {:strict, boolean()}
          | {:blank_date, :spaces | :zeros}
          | {:explicit_zero_ddi, boolean()}
          | {:modulus_check, boolean()}
          | {:allow_unchecked, boolean()}
          | {:allow_foreign_currency, boolean()}
          | {:check_originating, boolean()}
          | {:table, term()}
          | {:vol1, VOL1.t()}
          | {:serial_number, String.t()}
          | {:sun, String.t()}

  @doc """
  Encodes a `%Bacs18.Submission{}` (or single `%Bacs18.File{}`) into a flat
  Bacs Standard 18 binary.
  """
  @spec generate(Submission.t() | BacsFile.t(), [option()]) ::
          {:ok, binary()} | {:error, Error.t()}
  def generate(target, opts \\ []) when is_list(opts) do
    with {:ok, iodata} <- generate_iodata(target, opts) do
      {:ok, IO.iodata_to_binary(iodata)}
    end
  end

  @doc """
  Encodes a `%Bacs18.Submission{}` (or single `%Bacs18.File{}`) into iodata for
  low-allocation writing to files, sockets, or HTTP responses.
  """
  @spec generate_iodata(Submission.t() | BacsFile.t(), [option()]) ::
          {:ok, iodata()} | {:error, Error.t()}
  def generate_iodata(target, opts \\ []) when is_list(opts) do
    with {:ok, submission} <- prepare_submission(target, opts),
         :ok <- maybe_modulus_check(submission, opts),
         {:ok, eol} <- resolve_eol(submission, opts),
         trailing? = Keyword.get(opts, :trailing_newline, true),
         {:ok, vol1_bin} <- VOL1.encode(submission.vol1, opts),
         {:ok, file_lines} <- encode_files(submission.files, opts) do
      lines = [vol1_bin | file_lines]
      {:ok, intersperse_eol(lines, eol, trailing?)}
    end
  end

  @doc """
  Encodes a submission and writes its iodata directly to `path`.
  """
  @spec write_file(Submission.t() | BacsFile.t(), Path.t(), [option()]) ::
          :ok | {:error, Error.t()}
  def write_file(target, path, opts \\ []) when is_binary(path) and is_list(opts) do
    with {:ok, iodata} <- generate_iodata(target, opts) do
      case File.write(path, iodata) do
        :ok ->
          :ok

        {:error, posix} ->
          {:error,
           Error.new(:file_error, "failed to write #{path}: #{:file.format_error(posix)}",
             record_type: :submission,
             value: path,
             details: %{posix: posix}
           )}
      end
    end
  end

  @doc """
  Normalises a `%Bacs18.Submission{}` by applying `:contra` mode and recalculating
  `EOF1`, `EOF2`, and `UTL1` trailer labels without serialising to bytes.
  """
  @spec prepare(Submission.t() | BacsFile.t(), [option()]) ::
          {:ok, Submission.t()} | {:error, Error.t()}
  def prepare(target, opts \\ []) when is_list(opts) do
    prepare_submission(target, opts)
  end

  defp prepare_submission(%Submission{files: []}, _opts) do
    {:error,
     Error.new(:empty_submission, "cannot generate a submission with zero logical files",
       record_type: :submission
     )}
  end

  defp prepare_submission(%Submission{files: files} = sub, opts) do
    with {:ok, prepared_files} <- prepare_files(files, opts) do
      {:ok, %Submission{sub | files: prepared_files}}
    end
  end

  defp prepare_submission(%BacsFile{} = file, opts) do
    with {:ok, vol1} <- resolve_vol1(file, opts) do
      line_ending = Keyword.get(opts, :line_ending, :crlf)
      prepare_submission(%Submission{vol1: vol1, files: [file], line_ending: line_ending}, opts)
    end
  end

  defp prepare_submission(other, _opts) do
    {:error,
     Error.new(:invalid_format, "expected %Bacs18.Submission{} or %Bacs18.File{}",
       record_type: :submission,
       value: other
     )}
  end

  defp resolve_vol1(file, opts) do
    case Keyword.get(opts, :vol1) do
      %VOL1{} = vol1 ->
        {:ok, vol1}

      nil ->
        serial = Keyword.get(opts, :serial_number, file.hdr1.file_set_id)
        build_vol1_from_sun(serial, extract_sun_opt(file.hdr1, opts))

      other ->
        {:error,
         Error.new(:invalid_field, "invalid :vol1 option", record_type: :vol1, value: other)}
    end
  end

  defp extract_sun_opt(hdr1, opts) do
    case Keyword.fetch(opts, :sun) do
      {:ok, s} -> s
      :error -> extract_sun_or_nil(hdr1)
    end
  end

  defp extract_sun_or_nil(hdr1) do
    case HDR1.extract_sun(hdr1) do
      {:ok, s} -> s
      :error -> nil
    end
  end

  defp build_vol1_from_sun(serial, sun) when is_binary(sun) do
    {:ok, %VOL1{serial_number: serial, sun: sun}}
  end

  defp build_vol1_from_sun(_serial, _sun) do
    {:error,
     Error.new(
       :invalid_field,
       "generating from %Bacs18.File{} requires :vol1 or :sun option when HDR1 has a custom file_identifier",
       record_type: :vol1,
       field: :sun
     )}
  end

  defp prepare_files(files, opts) do
    contra_mode = Keyword.get(opts, :contra, :preserve)
    recalc? = Keyword.get(opts, :recalculate_trailers, true)

    files
    |> Enum.reduce_while({:ok, []}, fn %BacsFile{} = file, {:ok, acc} ->
      with {:ok, records} <- apply_contra_mode(file.records, contra_mode, opts),
           file_with_records = %BacsFile{file | records: records},
           {:ok, final_file} <- maybe_recalculate_trailers(file_with_records, recalc?, opts) do
        {:cont, {:ok, [final_file | acc]}}
      else
        {:error, err} -> {:halt, {:error, err}}
      end
    end)
    |> case do
      {:ok, list} -> {:ok, Enum.reverse(list)}
      error -> error
    end
  end

  defp apply_contra_mode(records, :preserve, _opts), do: {:ok, records}

  defp apply_contra_mode(records, :none, _opts) do
    {:ok, Enum.reject(records, &Record.contra?/1)}
  end

  defp apply_contra_mode(records, :auto, opts) do
    base_records = Enum.reject(records, &Record.contra?/1)

    with {:ok, contras} <- build_auto_contras(base_records, opts) do
      {:ok, base_records ++ contras}
    end
  end

  defp apply_contra_mode(_records, other, _opts) do
    {:error,
     Error.new(
       :invalid_field,
       "invalid :contra mode #{inspect(other)}; expected :preserve, :auto, or :none",
       record_type: :file,
       value: other
     )}
  end

  defp build_auto_contras(records, opts) do
    max_single = Record.max_amount()
    contra_ref = Keyword.get(opts, :contra_reference, "CONTRA")
    contra_free = Keyword.get(opts, :contra_free_format, "    ")
    contra_acct_name = Keyword.get(opts, :contra_account_name)

    {order, groups} = Enum.reduce(records, {[], %{}}, &group_record_for_contra/2)

    contra_opts = %{
      max_single: max_single,
      ref: contra_ref,
      free: contra_free,
      acct_name: contra_acct_name
    }

    contras =
      order
      |> Enum.reverse()
      |> Enum.flat_map(&expand_group_contras(Map.fetch!(groups, &1), contra_opts))

    {:ok, contras}
  end

  defp group_record_for_contra(%Record{} = rec, {ord, map}) do
    case TransactionCode.direction(rec.transaction_code) do
      {:ok, dir} when dir in [:credit, :debit] ->
        key =
          {rec.originating_sort_code, rec.originating_account_number, rec.processing_date, dir}

        upsert_contra_group(ord, map, key, dir, rec)

      _ ->
        {ord, map}
    end
  end

  defp upsert_contra_group(ord, map, key, dir, rec) do
    case Map.fetch(map, key) do
      {:ok, entry} ->
        {ord, Map.put(map, key, %{entry | amount: entry.amount + rec.amount})}

      :error ->
        entry = %{
          sort_code: rec.originating_sort_code,
          account_number: rec.originating_account_number,
          processing_date: rec.processing_date,
          direction: dir,
          originator_name: rec.originator_name,
          amount: rec.amount
        }

        {[key | ord], Map.put(map, key, entry)}
    end
  end

  defp expand_group_contras(%{amount: 0}, _contra_opts), do: []

  defp expand_group_contras(entry, cfg) do
    entry.amount
    |> split_amount(cfg.max_single)
    |> Enum.map(fn chunk_amount ->
      Record.build_contra(
        entry.direction,
        %{
          sort_code: entry.sort_code,
          account_number: entry.account_number,
          originator_name: entry.originator_name,
          amount: chunk_amount
        },
        account_name: cfg.acct_name || entry.originator_name,
        reference: cfg.ref,
        free_format: cfg.free,
        processing_date: entry.processing_date
      )
    end)
  end

  defp split_amount(total, max_chunk) when total <= max_chunk, do: [total]

  defp split_amount(total, max_chunk),
    do: [max_chunk | split_amount(total - max_chunk, max_chunk)]

  defp maybe_recalculate_trailers(%BacsFile{} = file, true, opts) do
    with {:ok, block_count} <- resolve_block_count(file.hdr2, length(file.records), opts) do
      eof1 = HDR1.to_eof1(file.hdr1, block_count)
      eof2 = HDR2.to_eof2(file.hdr2)
      utl1 = BacsFile.build_utl1(file, opts)
      {:ok, %BacsFile{file | eof1: eof1, eof2: eof2, utl1: utl1}}
    end
  end

  defp maybe_recalculate_trailers(%BacsFile{eof1: nil}, false, _opts) do
    {:error,
     Error.new(:missing_label, "EOF1 is required when recalculate_trailers: false",
       record_type: :eof1
     )}
  end

  defp maybe_recalculate_trailers(%BacsFile{eof2: nil}, false, _opts) do
    {:error,
     Error.new(:missing_label, "EOF2 is required when recalculate_trailers: false",
       record_type: :eof2
     )}
  end

  defp maybe_recalculate_trailers(%BacsFile{utl1: nil}, false, _opts) do
    {:error,
     Error.new(:missing_label, "UTL1 is required when recalculate_trailers: false",
       record_type: :utl1
     )}
  end

  defp maybe_recalculate_trailers(%BacsFile{} = file, false, _opts), do: {:ok, file}

  defp resolve_block_count(hdr2, record_count, opts) do
    case Keyword.get(opts, :block_count, :auto) do
      :auto ->
        {:ok, HDR2.block_count_for(hdr2, record_count)}

      :zero ->
        {:ok, 0}

      n when is_integer(n) and n >= 0 ->
        {:ok, n}

      other ->
        {:error,
         Error.new(:invalid_field, "invalid :block_count option",
           record_type: :eof1,
           field: :block_count,
           value: other
         )}
    end
  end

  defp maybe_modulus_check(submission, opts) do
    if Keyword.get(opts, :modulus_check, false) do
      case BankValidator.validate_submission(submission, opts) do
        {:ok, _report} ->
          :ok

        {:error, [%Error{} = first | _] = errors} ->
          {:error, %Error{first | details: Map.put(first.details, :errors, errors)}}
      end
    else
      :ok
    end
  end

  defp encode_files(files, opts) do
    files
    |> Enum.reduce_while({:ok, []}, fn file, {:ok, acc} ->
      case encode_single_file(file, opts) do
        {:ok, lines} -> {:cont, {:ok, [lines | acc]}}
        {:error, err} -> {:halt, {:error, err}}
      end
    end)
    |> case do
      {:ok, nested} -> {:ok, nested |> Enum.reverse() |> List.flatten()}
      error -> error
    end
  end

  defp encode_single_file(%BacsFile{} = file, opts) do
    rec_opts = Keyword.put(opts, :record_length, file.hdr2.record_length)

    with {:ok, hdr1} <- HDR1.encode(file.hdr1, opts),
         {:ok, hdr2} <- HDR2.encode(file.hdr2),
         {:ok, uhl1} <- UHL1.encode(file.uhl1, opts),
         {:ok, record_bins} <- encode_records(file.records, rec_opts),
         {:ok, eof1} <- HDR1.encode(file.eof1, opts),
         {:ok, eof2} <- HDR2.encode(file.eof2),
         {:ok, utl1} <- UTL1.encode(file.utl1) do
      {:ok, [hdr1, hdr2, uhl1] ++ record_bins ++ [eof1, eof2, utl1]}
    end
  end

  defp encode_records(records, opts) do
    records
    |> Enum.with_index(1)
    |> Enum.reduce_while({:ok, []}, fn {record, idx}, {:ok, acc} ->
      case Record.encode(record, opts) do
        {:ok, bin} ->
          {:cont, {:ok, [bin | acc]}}

        {:error, err} ->
          {:halt, {:error, Error.put_context(err, record_index: idx)}}
      end
    end)
    |> case do
      {:ok, bins} -> {:ok, Enum.reverse(bins)}
      error -> error
    end
  end

  defp resolve_eol(%Submission{line_ending: default_le}, opts) do
    case Keyword.get(opts, :line_ending, default_le) do
      :crlf ->
        {:ok, "\r\n"}

      :lf ->
        {:ok, "\n"}

      :none ->
        {:ok, <<>>}

      other ->
        {:error,
         Error.new(
           :invalid_line_ending,
           "invalid :line_ending #{inspect(other)}; expected :crlf, :lf, or :none",
           record_type: :submission,
           value: other
         )}
    end
  end

  defp intersperse_eol(lines, <<>>, _trailing?), do: lines
  defp intersperse_eol(lines, eol, true), do: Enum.map(lines, &[&1, eol])
  defp intersperse_eol(lines, eol, false), do: Enum.intersperse(lines, eol)
end
