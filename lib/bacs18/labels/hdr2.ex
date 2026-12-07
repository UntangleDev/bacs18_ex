defmodule Bacs18.Labels.HDR2 do
  @moduledoc """
  80-byte File Header Label 2 (`HDR2`) and End of File Label 2 (`EOF2`) record.

  Specifies the fixed-width record length (`100` for single-day or `106` for
  multi-day files) and block length (typically `2000` for 100-byte records or
  `2014` for 106-byte records).

  ## Wire Layout (1-based byte positions)

    * `1–4` (4): `"HDR2"` or `"EOF2"`
    * `5` (1): Record format indicator (literal `"F"` for fixed-length)
    * `6–10` (5): Block length (5 digits, zero-padded; e.g. `"02000"`, `"02014"`)
    * `11–15` (5): Record length (5 digits, zero-padded; `"00100"` or `"00106"`)
    * `16–50` (35): Reserved / system use (spaces)
    * `51–52` (2): Buffer offset (`"00"` or `"  "`)
    * `53–80` (28): Reserved (spaces)
  """

  alias Bacs18.{Charset, Error}

  @supported_record_lengths [100, 106]

  @type label_id :: :hdr2 | :eof2

  @type t :: %__MODULE__{
          label_id: label_id(),
          record_format: String.t(),
          block_length: pos_integer(),
          record_length: 100 | 106,
          buffer_offset: non_neg_integer() | nil
        }

  defstruct label_id: :hdr2,
            record_format: "F",
            block_length: 2000,
            record_length: 100,
            buffer_offset: 0

  @doc """
  Builds a default `HDR2` label for `record_length` (`100` → block length `2000`,
  `106` → block length `2014`).
  """
  @spec for_record_length(100 | 106) :: t()
  def for_record_length(100), do: %__MODULE__{record_length: 100, block_length: 2000}
  def for_record_length(106), do: %__MODULE__{record_length: 106, block_length: 2014}

  @doc """
  Returns the whole number of data records fitting inside a single block.
  """
  @spec records_per_block(t()) :: pos_integer()
  def records_per_block(%__MODULE__{block_length: bl, record_length: rl})
      when bl >= rl and rl > 0 do
    div(bl, rl)
  end

  def records_per_block(_), do: 1

  @doc """
  Computes the ISO 1001 block count for `record_count` data records.
  """
  @spec block_count_for(t(), non_neg_integer()) :: non_neg_integer()
  def block_count_for(_hdr2, 0), do: 0

  def block_count_for(%__MODULE__{} = hdr2, record_count)
      when is_integer(record_count) and record_count > 0 do
    per_block = records_per_block(hdr2)
    div(record_count + per_block - 1, per_block)
  end

  @doc """
  Mirrors an `HDR2` label into its matching `EOF2` trailer label.
  """
  @spec to_eof2(t()) :: t()
  def to_eof2(%__MODULE__{} = hdr2), do: %__MODULE__{hdr2 | label_id: :eof2}

  @doc """
  Parses an 80-byte `HDR2` binary.
  """
  @spec parse_hdr2(binary(), keyword()) :: {:ok, t()} | {:error, Error.t()}
  def parse_hdr2(binary, opts \\ []), do: parse_expected(binary, :hdr2, opts)

  @doc """
  Parses an 80-byte `EOF2` binary.
  """
  @spec parse_eof2(binary(), keyword()) :: {:ok, t()} | {:error, Error.t()}
  def parse_eof2(binary, opts \\ []), do: parse_expected(binary, :eof2, opts)

  @doc """
  Parses either an 80-byte `HDR2` or `EOF2` binary.
  """
  @spec parse(binary(), keyword()) :: {:ok, t()} | {:error, Error.t()}
  def parse(binary, opts \\ [])
  def parse(<<"HDR2", _::binary>> = binary, opts), do: parse_expected(binary, :hdr2, opts)
  def parse(<<"EOF2", _::binary>> = binary, opts), do: parse_expected(binary, :eof2, opts)

  def parse(binary, _opts) when is_binary(binary) and byte_size(binary) != 80 do
    {:error,
     Error.new(
       :invalid_length,
       "HDR2/EOF2 label must be exactly 80 bytes, got #{byte_size(binary)}",
       record_type: :hdr2,
       value: binary
     )}
  end

  def parse(binary, _opts) do
    {:error,
     Error.new(:invalid_label, "expected record starting with 'HDR2' or 'EOF2'",
       record_type: :hdr2,
       value: binary
     )}
  end

  defp parse_expected(
         <<prefix::binary-size(4), record_format::binary-size(1), block_len_raw::binary-size(5),
           record_len_raw::binary-size(5), reserved_1::binary-size(35),
           buffer_offset_raw::binary-size(2), reserved_2::binary-size(28)>>,
         expected_id,
         opts
       )
       when (expected_id == :hdr2 and prefix == "HDR2") or
              (expected_id == :eof2 and prefix == "EOF2") do
    strict? = Keyword.get(opts, :strict, true)

    with :ok <- validate_record_format(record_format, expected_id),
         {:ok, block_length} <- parse_uint(block_len_raw, :block_length, expected_id),
         {:ok, record_length} <- parse_uint(record_len_raw, :record_length, expected_id),
         :ok <- validate_record_length(record_length, expected_id),
         :ok <- validate_block_length(block_length, record_length, expected_id),
         :ok <- validate_reserved(reserved_1, :reserved_1, expected_id, strict?),
         {:ok, buffer_offset} <-
           parse_optional_uint(buffer_offset_raw, :buffer_offset, expected_id),
         :ok <- validate_reserved(reserved_2, :reserved_2, expected_id, strict?) do
      {:ok,
       %__MODULE__{
         label_id: expected_id,
         record_format: record_format,
         block_length: block_length,
         record_length: record_length,
         buffer_offset: buffer_offset
       }}
    end
  end

  defp parse_expected(binary, expected_id, _opts)
       when is_binary(binary) and byte_size(binary) != 80 do
    tag = label_prefix(expected_id)

    {:error,
     Error.new(
       :invalid_length,
       "#{tag} label must be exactly 80 bytes, got #{byte_size(binary)}",
       record_type: expected_id,
       value: binary
     )}
  end

  defp parse_expected(binary, expected_id, _opts) do
    tag = label_prefix(expected_id)

    {:error,
     Error.new(:invalid_label, "expected record starting with '#{tag}'",
       record_type: expected_id,
       value: binary
     )}
  end

  @spaces_35 String.duplicate(" ", 35)
  @spaces_28 String.duplicate(" ", 28)

  @doc """
  Encodes a `%Bacs18.Labels.HDR2{}` (`:hdr2` or `:eof2`) into an exact 80-byte binary.
  """
  @spec encode(t()) :: {:ok, <<_::640>>} | {:error, Error.t()}
  def encode(%__MODULE__{label_id: label_id} = label) when label_id in [:hdr2, :eof2] do
    prefix = label_prefix(label_id)

    with :ok <- validate_record_format(label.record_format, label_id),
         :ok <- validate_record_length(label.record_length, label_id),
         :ok <- validate_block_length(label.block_length, label.record_length, label_id),
         {:ok, block_len} <- format_uint(label.block_length, 5, :block_length, label_id),
         {:ok, record_len} <- format_uint(label.record_length, 5, :record_length, label_id),
         {:ok, buffer_offset} <-
           format_optional_uint(label.buffer_offset, 2, :buffer_offset, label_id) do
      encoded =
        <<prefix::binary-size(4), label.record_format::binary-size(1), block_len::binary-size(5),
          record_len::binary-size(5), @spaces_35, buffer_offset::binary-size(2), @spaces_28>>

      {:ok, encoded}
    end
  end

  defp label_prefix(:hdr2), do: "HDR2"
  defp label_prefix(:eof2), do: "EOF2"

  defp validate_record_format("F", _record_type), do: :ok

  defp validate_record_format(other, record_type) do
    {:error,
     Error.new(:invalid_field, "#{label_prefix(record_type)} record format must be 'F'",
       record_type: record_type,
       field: :record_format,
       value: other
     )}
  end

  defp validate_record_length(len, _record_type) when len in @supported_record_lengths, do: :ok

  defp validate_record_length(len, record_type) do
    {:error,
     Error.new(
       :invalid_field,
       "#{label_prefix(record_type)} record length must be 100 or 106, got #{inspect(len)}",
       record_type: record_type,
       field: :record_length,
       value: len
     )}
  end

  defp validate_block_length(bl, rl, _record_type)
       when is_integer(bl) and is_integer(rl) and bl >= rl and bl <= 99_999 do
    :ok
  end

  defp validate_block_length(bl, rl, record_type) do
    {:error,
     Error.new(
       :invalid_field,
       "#{label_prefix(record_type)} block length must be between #{rl} and 99999",
       record_type: record_type,
       field: :block_length,
       value: bl
     )}
  end

  defp parse_uint(raw, field, record_type) do
    case Charset.parse_uint(raw) do
      {:ok, value} ->
        {:ok, value}

      :error ->
        {:error,
         Error.new(
           :invalid_field,
           "#{label_prefix(record_type)} #{field} must contain only ASCII digits",
           record_type: record_type,
           field: field,
           value: raw
         )}
    end
  end

  defp parse_optional_uint(raw, field, record_type) do
    if Charset.all_spaces?(raw), do: {:ok, nil}, else: parse_uint(raw, field, record_type)
  end

  defp format_uint(value, width, field, record_type) do
    case Charset.format_uint(value, width) do
      {:ok, bin} ->
        {:ok, bin}

      {:error, :overflow} ->
        {:error,
         Error.new(:overflow, "#{label_prefix(record_type)} #{field} exceeds #{width} digits",
           record_type: record_type,
           field: field,
           value: value
         )}

      {:error, _} ->
        {:error,
         Error.new(
           :invalid_field,
           "#{label_prefix(record_type)} #{field} must be a non-negative integer",
           record_type: record_type,
           field: field,
           value: value
         )}
    end
  end

  defp format_optional_uint(nil, width, _field, _record_type),
    do: {:ok, :binary.copy(<<?\s>>, width)}

  defp format_optional_uint(value, width, field, record_type),
    do: format_uint(value, width, field, record_type)

  defp validate_reserved(_bin, _field, _record_type, false), do: :ok

  defp validate_reserved(bin, field, record_type, true) do
    if Charset.all_spaces?(bin) do
      :ok
    else
      {:error,
       Error.new(
         :invalid_field,
         "#{label_prefix(record_type)} reserved field #{field} must contain only spaces",
         record_type: record_type,
         field: field,
         value: bin
       )}
    end
  end
end
