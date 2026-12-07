defmodule Bacs18.Labels.HDR1 do
  @moduledoc """
  80-byte File Header Label 1 (`HDR1`) and End of File Label 1 (`EOF1`) record.

  Both labels share the identical ISO 1001 / Bacs Standard 18 byte layout,
  distinguished only by `label_id` (`:hdr1` → `"HDR1"`, `:eof1` → `"EOF1"`) and
  the `block_count` field (always `0` in `HDR1`, and either `0` or the count of
  data blocks in `EOF1`).

  ## Wire Layout (1-based byte positions)

    * `1–4` (4): `"HDR1"` or `"EOF1"`
    * `5–21` (17): File identifier (e.g. `"A<SUN>S  1      "`)
    * `22–27` (6): File set identifier (matches `VOL1.serial_number`)
    * `28–31` (4): File section number (typically `0001`)
    * `32–35` (4): File sequence number (`0001`, `0002`, ...)
    * `36–39` (4): Generation number (4 digits or spaces)
    * `40–41` (2): Generation version number (2 digits or spaces)
    * `42–47` (6): Creation date (`bYYDDD`)
    * `48–53` (6): Expiration date (`bYYDDD`, `"      "`, or `" 00000"`)
    * `54` (1): Accessibility indicator (`" "` or `"0"`)
    * `55–60` (6): Block count (6 digits, zero-padded)
    * `61–73` (13): System code (13 chars, space-padded)
    * `74–80` (7): Reserved (spaces)
  """

  alias Bacs18.{Charset, Error, JulianDate}

  @type label_id :: :hdr1 | :eof1

  @type t :: %__MODULE__{
          label_id: label_id(),
          file_identifier: String.t(),
          file_set_id: String.t(),
          section_number: non_neg_integer(),
          sequence_number: non_neg_integer(),
          generation_number: non_neg_integer() | nil,
          generation_version: non_neg_integer() | nil,
          creation_date: Date.t(),
          expiration_date: Date.t() | nil,
          accessibility: String.t(),
          block_count: non_neg_integer(),
          system_code: String.t()
        }

  @enforce_keys [:file_identifier, :file_set_id, :creation_date]
  defstruct [
    :file_identifier,
    :file_set_id,
    :creation_date,
    :expiration_date,
    label_id: :hdr1,
    section_number: 1,
    sequence_number: 1,
    generation_number: 1,
    generation_version: 0,
    accessibility: " ",
    block_count: 0,
    system_code: ""
  ]

  @doc """
  Builds the conventional Bacs Standard 18 17-character file identifier
  `"A<SUN>S  <file_suffix>"` (e.g. `"A123456S  1"`).

  ## Options

    * `:data_type` (1 char, default: `"A"`)
    * `:processing_flag` (1 char, default: `"S"` for standard)
    * `:suffix` (up to 7 chars, default: `"1"`)
  """
  @spec default_file_identifier(String.t(), keyword()) :: String.t()
  def default_file_identifier(sun, opts \\ []) when is_binary(sun) and is_list(opts) do
    data_type = Keyword.get(opts, :data_type, "A")
    flag = Keyword.get(opts, :processing_flag, "S")
    suffix = Keyword.get(opts, :suffix, "1")
    "#{data_type}#{sun}#{flag}  #{suffix}"
  end

  @doc """
  Extracts the 6-digit Service User Number from a standard `"A<SUN>..."` file identifier,
  or returns `:error` if the identifier uses a custom format.
  """
  @spec extract_sun(t()) :: {:ok, String.t()} | :error
  def extract_sun(%__MODULE__{file_identifier: <<"A", sun::binary-size(6), _::binary>>}) do
    if Charset.digits?(sun), do: {:ok, sun}, else: :error
  end

  def extract_sun(_), do: :error

  @doc """
  Mirrors an `HDR1` label into its matching `EOF1` trailer label with the given `block_count`.
  """
  @spec to_eof1(t(), non_neg_integer()) :: t()
  def to_eof1(%__MODULE__{} = hdr1, block_count \\ 0)
      when is_integer(block_count) and block_count >= 0 do
    %__MODULE__{hdr1 | label_id: :eof1, block_count: block_count}
  end

  @doc """
  Parses an 80-byte `HDR1` binary.
  """
  @spec parse_hdr1(binary(), keyword()) :: {:ok, t()} | {:error, Error.t()}
  def parse_hdr1(binary, opts \\ []), do: parse_expected(binary, :hdr1, opts)

  @doc """
  Parses an 80-byte `EOF1` binary.
  """
  @spec parse_eof1(binary(), keyword()) :: {:ok, t()} | {:error, Error.t()}
  def parse_eof1(binary, opts \\ []), do: parse_expected(binary, :eof1, opts)

  @doc """
  Parses either an 80-byte `HDR1` or `EOF1` binary.
  """
  @spec parse(binary(), keyword()) :: {:ok, t()} | {:error, Error.t()}
  def parse(<<"HDR1", _::binary>> = binary, opts), do: parse_expected(binary, :hdr1, opts)
  def parse(<<"EOF1", _::binary>> = binary, opts), do: parse_expected(binary, :eof1, opts)

  def parse(binary, _opts) when is_binary(binary) and byte_size(binary) != 80 do
    {:error,
     Error.new(
       :invalid_length,
       "HDR1/EOF1 label must be exactly 80 bytes, got #{byte_size(binary)}",
       record_type: :hdr1,
       value: binary
     )}
  end

  def parse(binary, _opts) do
    {:error,
     Error.new(:invalid_label, "expected record starting with 'HDR1' or 'EOF1'",
       record_type: :hdr1,
       value: binary
     )}
  end

  @doc false
  def parse(binary), do: parse(binary, [])

  defp parse_expected(
         <<prefix::binary-size(4), file_id_raw::binary-size(17), file_set_id_raw::binary-size(6),
           section_raw::binary-size(4), sequence_raw::binary-size(4),
           generation_raw::binary-size(4), gen_ver_raw::binary-size(2),
           creation_raw::binary-size(6), expiration_raw::binary-size(6),
           accessibility::binary-size(1), block_count_raw::binary-size(6),
           system_code_raw::binary-size(13), reserved::binary-size(7)>>,
         expected_id,
         opts
       )
       when (expected_id == :hdr1 and prefix == "HDR1") or
              (expected_id == :eof1 and prefix == "EOF1") do
    strict? = Keyword.get(opts, :strict, true)
    date_opts = Keyword.take(opts, [:pivot, :century])

    with :ok <- validate_charset(file_id_raw, :file_identifier, expected_id),
         :ok <- validate_non_blank(file_id_raw, :file_identifier, expected_id),
         :ok <- validate_charset(file_set_id_raw, :file_set_id, expected_id),
         {:ok, section_number} <- parse_uint(section_raw, :section_number, expected_id),
         {:ok, sequence_number} <- parse_uint(sequence_raw, :sequence_number, expected_id),
         {:ok, generation_number} <-
           parse_optional_uint(generation_raw, :generation_number, expected_id),
         {:ok, generation_version} <-
           parse_optional_uint(gen_ver_raw, :generation_version, expected_id),
         {:ok, creation_date} <-
           parse_date(creation_raw, :creation_date, expected_id, date_opts),
         {:ok, expiration_date} <-
           parse_optional_date(expiration_raw, :expiration_date, expected_id, date_opts),
         :ok <- validate_accessibility(accessibility, expected_id),
         {:ok, block_count} <- parse_uint(block_count_raw, :block_count, expected_id),
         :ok <- validate_charset(system_code_raw, :system_code, expected_id),
         :ok <- validate_reserved(reserved, expected_id, strict?) do
      {:ok,
       %__MODULE__{
         label_id: expected_id,
         file_identifier: Charset.trim_trailing_spaces(file_id_raw),
         file_set_id: Charset.trim_trailing_spaces(file_set_id_raw),
         section_number: section_number,
         sequence_number: sequence_number,
         generation_number: generation_number,
         generation_version: generation_version,
         creation_date: creation_date,
         expiration_date: expiration_date,
         accessibility: accessibility,
         block_count: block_count,
         system_code: Charset.trim_trailing_spaces(system_code_raw)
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

  @doc """
  Encodes a `%Bacs18.Labels.HDR1{}` (`:hdr1` or `:eof1`) into an exact 80-byte binary.
  """
  @spec encode(t(), keyword()) :: {:ok, <<_::640>>} | {:error, Error.t()}
  def encode(%__MODULE__{label_id: label_id} = label, opts \\ [])
      when label_id in [:hdr1, :eof1] and is_list(opts) do
    prefix = label_prefix(label_id)
    blank_date = Keyword.get(opts, :blank_date, :spaces)

    with {:ok, file_id} <- format_text(label.file_identifier, 17, :file_identifier, label_id),
         :ok <- validate_non_blank(file_id, :file_identifier, label_id),
         {:ok, file_set_id} <- format_text(label.file_set_id, 6, :file_set_id, label_id),
         {:ok, section} <- format_uint(label.section_number, 4, :section_number, label_id),
         {:ok, sequence} <- format_uint(label.sequence_number, 4, :sequence_number, label_id),
         {:ok, generation} <-
           format_optional_uint(label.generation_number, 4, :generation_number, label_id),
         {:ok, gen_ver} <-
           format_optional_uint(label.generation_version, 2, :generation_version, label_id),
         {:ok, creation} <- encode_date(label.creation_date, :creation_date, label_id),
         {:ok, expiration} <-
           encode_optional_date(label.expiration_date, :expiration_date, label_id, blank_date),
         :ok <- validate_accessibility(label.accessibility, label_id),
         {:ok, block_count} <- format_uint(label.block_count, 6, :block_count, label_id),
         {:ok, system_code} <- format_text(label.system_code, 13, :system_code, label_id) do
      encoded =
        <<prefix::binary-size(4), file_id::binary-size(17), file_set_id::binary-size(6),
          section::binary-size(4), sequence::binary-size(4), generation::binary-size(4),
          gen_ver::binary-size(2), creation::binary-size(6), expiration::binary-size(6),
          label.accessibility::binary-size(1), block_count::binary-size(6),
          system_code::binary-size(13), "       ">>

      {:ok, encoded}
    end
  end

  defp label_prefix(:hdr1), do: "HDR1"
  defp label_prefix(:eof1), do: "EOF1"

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
    if Charset.all_spaces?(raw) do
      {:ok, nil}
    else
      parse_uint(raw, field, record_type)
    end
  end

  defp parse_date(raw, field, record_type, opts) do
    case JulianDate.parse(raw, opts) do
      {:ok, date} -> {:ok, date}
      {:error, err} -> {:error, Error.put_context(err, record_type: record_type, field: field)}
    end
  end

  defp parse_optional_date(raw, field, record_type, opts) do
    case JulianDate.parse_optional(raw, opts) do
      {:ok, date} -> {:ok, date}
      {:error, err} -> {:error, Error.put_context(err, record_type: record_type, field: field)}
    end
  end

  defp encode_date(date, field, record_type) do
    case JulianDate.encode(date) do
      {:ok, bin} -> {:ok, bin}
      {:error, err} -> {:error, Error.put_context(err, record_type: record_type, field: field)}
    end
  end

  defp encode_optional_date(date, field, record_type, blank_date) do
    case JulianDate.encode_optional(date, blank: blank_date) do
      {:ok, bin} -> {:ok, bin}
      {:error, err} -> {:error, Error.put_context(err, record_type: record_type, field: field)}
    end
  end

  defp validate_accessibility(acc, _record_type) when acc in [" ", "0"], do: :ok

  defp validate_accessibility(acc, record_type) do
    {:error,
     Error.new(
       :invalid_field,
       "#{label_prefix(record_type)} accessibility indicator must be ' ' or '0'",
       record_type: record_type,
       field: :accessibility,
       value: acc
     )}
  end

  defp validate_non_blank(bin, field, record_type) do
    if Charset.all_spaces?(bin) do
      {:error,
       Error.new(:invalid_field, "#{label_prefix(record_type)} #{field} cannot be blank",
         record_type: record_type,
         field: field,
         value: bin
       )}
    else
      :ok
    end
  end

  defp validate_charset(bin, field, record_type) do
    if Charset.valid?(bin) do
      :ok
    else
      {:error,
       Error.new(
         :invalid_charset,
         "#{label_prefix(record_type)} #{field} contains invalid Bacs characters",
         record_type: record_type,
         field: field,
         value: bin
       )}
    end
  end

  defp validate_reserved(_bin, _record_type, false), do: :ok

  defp validate_reserved(bin, record_type, true) do
    if Charset.all_spaces?(bin) do
      :ok
    else
      {:error,
       Error.new(:invalid_field, "#{label_prefix(record_type)} reserved bytes must be spaces",
         record_type: record_type,
         field: :reserved,
         value: bin
       )}
    end
  end

  defp format_text(value, width, field, record_type) do
    case Charset.format_text(value, width) do
      {:ok, bin} ->
        {:ok, bin}

      {:error, :too_long} ->
        {:error,
         Error.new(
           :invalid_length,
           "#{label_prefix(record_type)} #{field} exceeds #{width} bytes",
           record_type: record_type,
           field: field,
           value: value
         )}

      {:error, :invalid_charset} ->
        {:error,
         Error.new(
           :invalid_charset,
           "#{label_prefix(record_type)} #{field} contains invalid Bacs characters",
           record_type: record_type,
           field: field,
           value: value
         )}

      {:error, :invalid_type} ->
        {:error,
         Error.new(:invalid_field, "#{label_prefix(record_type)} #{field} must be a binary",
           record_type: record_type,
           field: field,
           value: value
         )}
    end
  end

  defp format_uint(value, width, field, record_type) do
    case Charset.format_uint(value, width) do
      {:ok, bin} ->
        {:ok, bin}

      {:error, :overflow} ->
        {:error,
         Error.new(
           :overflow,
           "#{label_prefix(record_type)} #{field} exceeds #{width} digits",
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
end
