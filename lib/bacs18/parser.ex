defmodule Bacs18.Parser do
  @moduledoc """
  Zero-split binary pattern matching parser and constant-memory file streamer
  for UK Bacs Standard 18 (STD18) submissions.

  Supports all three wire encodings encountered in production UK banking:

    * **Contiguous (`:none`)** — raw ISO 1001 / BACSTEL-IP byte stream with no
      line delimiters between records (`80`-byte labels and `100`/`106`-byte
      data records packed back-to-back).
    * **CRLF (`:crlf`)** — Windows/ERP line endings (`\\r\\n`).
    * **LF (`:lf`)** — Unix line endings (`\\n`).

  Multi-file volumes (`VOL1` followed by multiple `HDR1..UTL1` logical files)
  are parsed natively in a single forward scan with exact `line` (1-based record
  number) and `byte_offset` diagnostics.
  """

  alias Bacs18.Error
  alias Bacs18.File, as: BacsFile
  alias Bacs18.Labels.{HDR1, HDR2, UHL1, UTL1, VOL1}
  alias Bacs18.{Record, Submission, Validator}

  @stream_chunk_size 65_536

  @type line_ending_opt :: :auto | :crlf | :lf | :none

  @type stream_event ::
          {:vol1, VOL1.t()}
          | {:hdr1, HDR1.t()}
          | {:hdr2, HDR2.t()}
          | {:uhl1, UHL1.t()}
          | {:record, Record.t(), pos_integer()}
          | {:eof1, HDR1.t()}
          | {:eof2, HDR2.t()}
          | {:utl1, UTL1.t()}
          | {:error, Error.t()}

  @type option ::
          {:line_ending, line_ending_opt()}
          | {:strict, boolean()}
          | {:validate, boolean()}
          | {:require_balanced, boolean()}
          | {:check_sequence, boolean()}
          | {:check_block_count, :lenient | :strict | :ignore}
          | {:reject_zero_payments, boolean()}
          | {:pivot, 0..100}
          | {:century, 1900 | 2000}

  @doc """
  Parses a complete Bacs Standard 18 binary into `{:ok, %Bacs18.Submission{}}`
  or `{:error, %Bacs18.Error{}}`.

  By default (`validate: true`), runs `Bacs18.Validator.validate/2` after parsing
  to reconcile `VOL1`/`HDR1`/`EOF1`, `HDR2`/`EOF2`, and `UTL1` control totals.
  If multiple validation errors occur, returns the first error with all errors
  accessible under `error.details.errors`.
  """
  @spec parse(binary(), [option()]) :: {:ok, Submission.t()} | {:error, Error.t()}
  def parse(binary, opts \\ [])

  def parse(binary, opts) when is_binary(binary) and is_list(opts) do
    requested_le = Keyword.get(opts, :line_ending, :auto)

    with {:ok, vol1_raw, rest, line_ending, offset_after_vol1} <-
           take_vol1_and_detect_eol(binary, requested_le),
         {:ok, vol1} <-
           VOL1.parse(vol1_raw, opts) |> attach_ctx(line: 1, byte_offset: 0, record_type: :vol1),
         {:ok, files} <- parse_files(rest, line_ending, 2, offset_after_vol1, [], opts) do
      submission = %Submission{
        vol1: vol1,
        files: files,
        line_ending: line_ending
      }

      maybe_validate_submission(submission, opts)
    end
  end

  def parse(other, _opts) do
    {:error,
     Error.new(:invalid_format, "expected a binary Bacs Standard 18 payload",
       record_type: :submission,
       value: other
     )}
  end

  defp maybe_validate_submission(submission, opts) do
    if Keyword.get(opts, :validate, true) do
      do_validate_submission(submission, opts)
    else
      {:ok, submission}
    end
  end

  defp do_validate_submission(submission, opts) do
    case Validator.validate(submission, opts) do
      :ok ->
        {:ok, submission}

      {:error, [%Error{} = first | _] = all} ->
        {:error, %Error{first | details: Map.put(first.details, :errors, all)}}
    end
  end

  @doc """
  Reads and parses a Bacs Standard 18 file from disk.
  """
  @spec parse_file(Path.t(), [option()]) :: {:ok, Submission.t()} | {:error, Error.t()}
  def parse_file(path, opts \\ []) when is_binary(path) and is_list(opts) do
    case File.read(path) do
      {:ok, binary} ->
        parse(binary, opts)

      {:error, posix} ->
        {:error,
         Error.new(:file_error, "failed to read #{path}: #{:file.format_error(posix)}",
           record_type: :submission,
           value: path,
           details: %{posix: posix}
         )}
    end
  end

  @doc """
  Streams parsed label and data records from a file on disk using fixed-size
  binary chunks (`#{@stream_chunk_size}` bytes), keeping memory usage constant
  even for very large dividend runs.

  Emits `{:vol1, _}`, `{:hdr1, _}`, `{:hdr2, _}`, `{:uhl1, _}`,
  `{:record, record, index}`, `{:eof1, _}`, `{:eof2, _}`, `{:utl1, _}`, or
  `{:error, %Bacs18.Error{}}` (which terminates the stream cleanly).
  """
  @spec stream_file(Path.t(), [option()]) :: Enumerable.t(stream_event())
  def stream_file(path, opts \\ []) when is_binary(path) and is_list(opts) do
    chunk_size = Keyword.get(opts, :chunk_size, @stream_chunk_size)

    Stream.resource(
      fn -> init_stream(path, chunk_size, opts) end,
      &next_stream_event/1,
      &close_stream/1
    )
  end

  # --- Binary parsing internals ---

  defp take_vol1_and_detect_eol(binary, requested_le) when byte_size(binary) < 80 do
    _ = requested_le

    {:error,
     Error.new(
       :unexpected_eof,
       "expected 80-byte VOL1 header label, got #{byte_size(binary)} bytes",
       record_type: :vol1,
       line: 1,
       byte_offset: 0,
       value: binary
     )}
  end

  defp take_vol1_and_detect_eol(<<"VOL1", _::binary-size(76)>> = vol1_only, requested_le) do
    le = if requested_le == :auto, do: :none, else: requested_le
    {:ok, vol1_only, <<>>, le, 80}
  end

  defp take_vol1_and_detect_eol(
         <<vol1_raw::binary-size(80), rest::binary>>,
         :auto
       ) do
    case rest do
      <<"\r\n", after_eol::binary>> -> {:ok, vol1_raw, after_eol, :crlf, 82}
      <<"\n", after_eol::binary>> -> {:ok, vol1_raw, after_eol, :lf, 81}
      _ -> {:ok, vol1_raw, rest, :none, 80}
    end
  end

  defp take_vol1_and_detect_eol(<<vol1_raw::binary-size(80), rest::binary>>, le)
       when le in [:crlf, :lf, :none] do
    case consume_eol(rest, le, false, :vol1, 1, 80) do
      {:ok, after_eol, eol_len} -> {:ok, vol1_raw, after_eol, le, 80 + eol_len}
      {:error, err} -> {:error, err}
    end
  end

  defp take_vol1_and_detect_eol(_binary, other) do
    {:error,
     Error.new(
       :invalid_line_ending,
       "unsupported :line_ending option #{inspect(other)}; expected :auto, :crlf, :lf, or :none",
       record_type: :submission,
       value: other
     )}
  end

  defp parse_files(<<>>, _le, line, offset, [], _opts) do
    {:error,
     Error.new(:empty_submission, "expected HDR1 label after VOL1, reached end of input",
       record_type: :hdr1,
       line: line,
       byte_offset: offset
     )}
  end

  defp parse_files(<<>>, _le, _line, _offset, acc, _opts) do
    {:ok, Enum.reverse(acc)}
  end

  defp parse_files(<<"HDR1", _::binary>> = rest, le, line, offset, acc, opts) do
    with {:ok, file, next_rest, next_line, next_offset} <-
           parse_single_file(rest, le, line, offset, opts) do
      parse_files(next_rest, le, next_line, next_offset, [file | acc], opts)
    end
  end

  defp parse_files(rest, _le, line, offset, _acc, _opts) do
    {:error,
     Error.new(
       :trailing_data,
       "unexpected data where HDR1 or end-of-file was expected",
       record_type: :submission,
       line: line,
       byte_offset: offset,
       value: rest
     )}
  end

  defp parse_single_file(rest, le, line, offset, opts) do
    with {:ok, hdr1_raw, rest, offset1} <- take_fixed(rest, 80, le, false, :hdr1, line, offset),
         {:ok, hdr1} <-
           HDR1.parse_hdr1(hdr1_raw, opts)
           |> attach_ctx(line: line, byte_offset: offset, record_type: :hdr1),
         {:ok, hdr2_raw, rest, offset2} <-
           take_fixed(rest, 80, le, false, :hdr2, line + 1, offset1),
         {:ok, hdr2} <-
           HDR2.parse_hdr2(hdr2_raw, opts)
           |> attach_ctx(line: line + 1, byte_offset: offset1, record_type: :hdr2),
         {:ok, uhl1_raw, rest, offset3} <-
           take_fixed(rest, 80, le, false, :uhl1, line + 2, offset2),
         {:ok, uhl1} <-
           UHL1.parse(uhl1_raw, opts)
           |> attach_ctx(line: line + 2, byte_offset: offset2, record_type: :uhl1),
         {:ok, records, rest, line_eof1, offset_eof1} <-
           parse_records(rest, hdr2.record_length, le, line + 3, 1, offset3, [], opts),
         {:ok, eof1_raw, rest, offset_eof2} <-
           take_fixed(rest, 80, le, false, :eof1, line_eof1, offset_eof1),
         {:ok, eof1} <-
           HDR1.parse_eof1(eof1_raw, opts)
           |> attach_ctx(line: line_eof1, byte_offset: offset_eof1, record_type: :eof1),
         {:ok, eof2_raw, rest, offset_utl1} <-
           take_fixed(rest, 80, le, false, :eof2, line_eof1 + 1, offset_eof2),
         {:ok, eof2} <-
           HDR2.parse_eof2(eof2_raw, opts)
           |> attach_ctx(line: line_eof1 + 1, byte_offset: offset_eof2, record_type: :eof2),
         {:ok, utl1_raw, rest, offset_end} <-
           take_fixed(rest, 80, le, true, :utl1, line_eof1 + 2, offset_utl1),
         {:ok, utl1} <-
           UTL1.parse(utl1_raw, opts)
           |> attach_ctx(line: line_eof1 + 2, byte_offset: offset_utl1, record_type: :utl1) do
      file = %BacsFile{
        hdr1: hdr1,
        hdr2: hdr2,
        uhl1: uhl1,
        records: records,
        eof1: eof1,
        eof2: eof2,
        utl1: utl1
      }

      {:ok, file, rest, line_eof1 + 3, offset_end}
    end
  end

  defp parse_records(<<"EOF1", _::binary>> = rest, _rec_len, _le, line, _idx, offset, acc, _opts) do
    {:ok, Enum.reverse(acc), rest, line, offset}
  end

  defp parse_records(<<>>, _rec_len, _le, line, _idx, offset, _acc, _opts) do
    {:error,
     Error.new(
       :unexpected_eof,
       "unexpected end of input while reading data records (missing EOF1)",
       record_type: :eof1,
       line: line,
       byte_offset: offset
     )}
  end

  defp parse_records(rest, rec_len, le, line, idx, offset, acc, opts) do
    rec_opts = Keyword.put(opts, :record_length, rec_len)

    ctx = [line: line, record_index: idx, byte_offset: offset, record_type: :record]

    with {:ok, raw, next_rest, next_offset} <-
           take_fixed(rest, rec_len, le, false, :record, line, offset),
         {:ok, record} <- raw |> Record.parse(rec_opts) |> attach_ctx(ctx) do
      parse_records(next_rest, rec_len, le, line + 1, idx + 1, next_offset, [record | acc], opts)
    end
  end

  defp take_fixed(rest, expected_len, le, allow_eof_without_eol?, record_type, line, offset) do
    case rest do
      <<chunk::binary-size(^expected_len), after_chunk::binary>> ->
        case consume_eol(
               after_chunk,
               le,
               allow_eof_without_eol?,
               record_type,
               line,
               offset + expected_len
             ) do
          {:ok, next_rest, eol_len} ->
            {:ok, chunk, next_rest, offset + expected_len + eol_len}

          {:error, err} ->
            {:error, err}
        end

      short ->
        actual_len = first_line_length(short, le)

        if actual_len != byte_size(short) do
          {:error,
           Error.new(
             :invalid_length,
             "expected #{expected_len}-byte #{record_type} record, got #{actual_len} bytes",
             record_type: record_type,
             line: line,
             byte_offset: offset,
             value: binary_part(short, 0, actual_len)
           )}
        else
          {:error,
           Error.new(
             :unexpected_eof,
             "expected #{expected_len}-byte #{record_type} record, got #{byte_size(short)} bytes before EOF",
             record_type: record_type,
             line: line,
             byte_offset: offset,
             value: short
           )}
        end
    end
  end

  defp consume_eol(rest, :none, _allow_eof?, _type, _line, _offset), do: {:ok, rest, 0}
  defp consume_eol(<<>>, _le, true, _type, _line, _offset), do: {:ok, <<>>, 0}

  defp consume_eol(<<"\r\n", rest::binary>>, :crlf, _allow_eof?, _type, _line, _offset),
    do: {:ok, rest, 2}

  defp consume_eol(<<"\n", rest::binary>>, :lf, _allow_eof?, _type, _line, _offset),
    do: {:ok, rest, 1}

  defp consume_eol(<<>>, le, false, type, line, offset) do
    {:error,
     Error.new(
       :unexpected_eof,
       "expected #{eol_name(le)} terminator after #{type}, reached EOF",
       record_type: type,
       line: line,
       byte_offset: offset
     )}
  end

  defp consume_eol(other, le, _allow_eof?, type, line, offset) do
    {:error,
     Error.new(
       :invalid_line_ending,
       "expected #{eol_name(le)} after fixed-width #{type} record (check record byte length)",
       record_type: type,
       line: line,
       byte_offset: offset,
       value: binary_part(other, 0, min(byte_size(other), 16))
     )}
  end

  defp first_line_length(bin, :crlf) do
    case :binary.match(bin, "\r\n") do
      {pos, _} -> pos
      :nomatch -> first_line_length(bin, :lf)
    end
  end

  defp first_line_length(bin, :lf) do
    case :binary.match(bin, "\n") do
      {pos, _} -> pos
      :nomatch -> byte_size(bin)
    end
  end

  defp first_line_length(bin, :none), do: byte_size(bin)

  defp eol_name(:crlf), do: "CRLF (\\r\\n)"
  defp eol_name(:lf), do: "LF (\\n)"

  defp attach_ctx({:ok, val}, _ctx), do: {:ok, val}
  defp attach_ctx({:error, %Error{} = err}, ctx), do: {:error, Error.put_context(err, ctx)}

  # --- Constant-memory streaming state machine ---

  defp init_stream(path, chunk_size, opts) do
    case :file.open(path, [:read, :raw, :binary]) do
      {:ok, fd} ->
        %{
          fd: fd,
          eof?: false,
          buffer: <<>>,
          chunk_size: chunk_size,
          state: :vol1,
          line_ending: Keyword.get(opts, :line_ending, :auto),
          record_length: 100,
          line: 1,
          record_index: 1,
          offset: 0,
          files_seen: 0,
          opts: opts
        }

      {:error, posix} ->
        %{
          fd: nil,
          state:
            {:pending_error,
             Error.new(:file_error, "failed to open #{path}: #{:file.format_error(posix)}",
               record_type: :submission,
               value: path,
               details: %{posix: posix}
             )}
        }
    end
  end

  defp next_stream_event(%{state: :done} = st), do: {:halt, st}

  defp next_stream_event(%{state: {:pending_error, err}} = st) do
    {[{:error, err}], %{st | state: :done}}
  end

  defp next_stream_event(%{state: :vol1} = st) do
    with {:ok, st} <- fill_buffer(st, 82),
         {:ok, vol1_raw, rest, le, next_offset} <-
           stream_step(st, take_vol1_and_detect_eol(st.buffer, st.line_ending)),
         {:ok, vol1} <-
           stream_step(
             st,
             VOL1.parse(vol1_raw, st.opts)
             |> attach_ctx(line: 1, byte_offset: 0, record_type: :vol1)
           ) do
      next_st = %{
        st
        | buffer: rest,
          line_ending: le,
          state: :maybe_hdr1,
          line: 2,
          offset: next_offset
      }

      {[{:vol1, vol1}], next_st}
    end
  end

  defp next_stream_event(%{state: :maybe_hdr1} = st) do
    with {:ok, st} <- fill_buffer(st, 82) do
      dispatch_maybe_hdr1(st)
    end
  end

  defp next_stream_event(%{state: :hdr2} = st) do
    stream_label(st, :hdr2, false, &HDR2.parse_hdr2(&1, st.opts), fn hdr2, next_st ->
      {[{:hdr2, hdr2}], %{next_st | state: :uhl1, record_length: hdr2.record_length}}
    end)
  end

  defp next_stream_event(%{state: :uhl1} = st) do
    stream_label(st, :uhl1, false, &UHL1.parse(&1, st.opts), fn uhl1, next_st ->
      {[{:uhl1, uhl1}], %{next_st | state: :records, record_index: 1}}
    end)
  end

  defp next_stream_event(%{state: :records} = st) do
    with {:ok, st} <- fill_buffer(st, st.record_length + 2) do
      dispatch_record_event(st)
    end
  end

  defp next_stream_event(%{state: :eof2} = st) do
    stream_label(st, :eof2, false, &HDR2.parse_eof2(&1, st.opts), fn eof2, next_st ->
      {[{:eof2, eof2}], %{next_st | state: :utl1}}
    end)
  end

  defp next_stream_event(%{state: :utl1} = st) do
    stream_label(st, :utl1, true, &UTL1.parse(&1, st.opts), fn utl1, next_st ->
      {[{:utl1, utl1}], %{next_st | state: :maybe_hdr1, files_seen: next_st.files_seen + 1}}
    end)
  end

  defp dispatch_maybe_hdr1(%{buffer: <<>>, files_seen: 0} = st) do
    emit_error(
      st,
      Error.new(:empty_submission, "expected HDR1 label after VOL1, reached end of input",
        record_type: :hdr1,
        line: st.line,
        byte_offset: st.offset
      )
    )
  end

  defp dispatch_maybe_hdr1(%{buffer: <<>>} = st), do: {:halt, %{st | state: :done}}

  defp dispatch_maybe_hdr1(%{buffer: <<"HDR1", _::binary>>} = st) do
    stream_label(st, :hdr1, false, &HDR1.parse_hdr1(&1, st.opts), fn hdr1, next_st ->
      {[{:hdr1, hdr1}], %{next_st | state: :hdr2}}
    end)
  end

  defp dispatch_maybe_hdr1(st) do
    emit_error(
      st,
      Error.new(:trailing_data, "unexpected data where HDR1 or end-of-file was expected",
        record_type: :submission,
        line: st.line,
        byte_offset: st.offset,
        value: st.buffer
      )
    )
  end

  defp dispatch_record_event(%{buffer: <<"EOF1", _::binary>>} = st) do
    stream_label(st, :eof1, false, &HDR1.parse_eof1(&1, st.opts), fn eof1, next_st ->
      {[{:eof1, eof1}], %{next_st | state: :eof2}}
    end)
  end

  defp dispatch_record_event(%{buffer: <<>>} = st) do
    emit_error(
      st,
      Error.new(
        :unexpected_eof,
        "unexpected end of input while reading data records (missing EOF1)",
        record_type: :eof1,
        line: st.line,
        byte_offset: st.offset
      )
    )
  end

  defp dispatch_record_event(st) do
    rec_opts = Keyword.put(st.opts, :record_length, st.record_length)

    ctx = [
      line: st.line,
      record_index: st.record_index,
      byte_offset: st.offset,
      record_type: :record
    ]

    with {:ok, raw, rest, next_offset} <-
           stream_step(
             st,
             take_fixed(
               st.buffer,
               st.record_length,
               st.line_ending,
               false,
               :record,
               st.line,
               st.offset
             )
           ),
         {:ok, record} <- stream_step(st, raw |> Record.parse(rec_opts) |> attach_ctx(ctx)) do
      idx = st.record_index

      next_st = %{
        st
        | buffer: rest,
          line: st.line + 1,
          record_index: idx + 1,
          offset: next_offset
      }

      {[{:record, record, idx}], next_st}
    end
  end

  defp stream_label(st, type, allow_eof?, parse_fn, on_ok) do
    ctx = [line: st.line, byte_offset: st.offset, record_type: type]

    with {:ok, st} <- fill_buffer(st, 82),
         {:ok, raw, rest, next_offset} <-
           stream_step(
             st,
             take_fixed(st.buffer, 80, st.line_ending, allow_eof?, type, st.line, st.offset)
           ),
         {:ok, label} <- stream_step(st, raw |> parse_fn.() |> attach_ctx(ctx)) do
      next_st = %{st | buffer: rest, line: st.line + 1, offset: next_offset}
      on_ok.(label, next_st)
    end
  end

  defp stream_step(st, {:error, err}), do: emit_error(st, err)
  defp stream_step(_st, ok_tuple), do: ok_tuple

  defp emit_error(st, err), do: {[{:error, err}], %{st | state: :done}}

  defp fill_buffer(%{eof?: true} = st, _min_bytes), do: {:ok, st}

  defp fill_buffer(%{buffer: buf} = st, min_bytes) when byte_size(buf) >= min_bytes,
    do: {:ok, st}

  defp fill_buffer(%{fd: fd, buffer: buf, chunk_size: chunk_size} = st, min_bytes) do
    case :file.read(fd, max(chunk_size, min_bytes)) do
      {:ok, chunk} ->
        fill_buffer(%{st | buffer: buf <> chunk}, min_bytes)

      :eof ->
        {:ok, %{st | eof?: true}}

      {:error, posix} ->
        err =
          Error.new(:file_error, "stream read failed: #{:file.format_error(posix)}",
            record_type: :submission,
            details: %{posix: posix}
          )

        emit_error(%{st | eof?: true}, err)
    end
  end

  defp close_stream(%{fd: nil}), do: :ok
  defp close_stream(%{fd: fd}), do: :file.close(fd)
end
