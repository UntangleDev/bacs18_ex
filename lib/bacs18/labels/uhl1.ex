defmodule Bacs18.Labels.UHL1 do
  @moduledoc """
  80-byte User Header Label 1 (`UHL1`) record for Bacs Standard 18 files.

  Carries the designated Bacs processing day, currency/country indicators,
  work code (e.g. `"1 DAILY"` for single-day or `"4 MULTI"` for multi-day files),
  and sequential file number.

  ## Wire Layout (1-based byte positions)

    * `1–4` (4): Literal `"UHL1"`
    * `5–10` (6): Processing date (`bYYDDD`, or blank for multi-day files)
    * `11–16` (6): Identifying number of receiving party (typically `"999999"`)
    * `17–20` (4): Reserved (spaces)
    * `21–22` (2): Currency code (`"00"` or `"  "` for GBP)
    * `23–28` (6): Country code (`"000000"` or `"      "`)
    * `29–37` (9): Work code (e.g. `"1 DAILY  "`, `"4 MULTI  "`)
    * `38–40` (3): File number (3 digits zero-padded, e.g. `"001"`, or `"   "`)
    * `41–47` (7): Reserved (spaces)
    * `48–54` (7): Audit print identifier (spaces or identifier such as `"AUD0001"`)
    * `55–80` (26): User / bureau reserved (26 chars)
  """

  alias Bacs18.{Charset, Error, JulianDate}

  @type t :: %__MODULE__{
          processing_date: Date.t() | nil,
          receiver_id: String.t(),
          currency_code: String.t(),
          country_code: String.t(),
          work_code: String.t(),
          file_number: non_neg_integer() | nil,
          audit_print_id: String.t(),
          user_data: String.t()
        }

  defstruct processing_date: nil,
            receiver_id: "999999",
            currency_code: "00",
            country_code: "000000",
            work_code: "1 DAILY",
            file_number: 1,
            audit_print_id: "",
            user_data: ""

  @doc """
  Returns `true` if this `UHL1` declares a multi-processing-day file (`"4 MULTI"`).
  """
  @spec multi_day?(t()) :: boolean()
  def multi_day?(%__MODULE__{work_code: work_code}) when is_binary(work_code) do
    String.trim(work_code) == "4 MULTI"
  end

  @doc """
  Parses an 80-byte `UHL1` binary into `%Bacs18.Labels.UHL1{}`.
  """
  @spec parse(binary(), keyword()) :: {:ok, t()} | {:error, Error.t()}
  def parse(binary, opts \\ [])

  def parse(
        <<"UHL1", proc_date_raw::binary-size(6), receiver_id::binary-size(6),
          receiver_reserved::binary-size(4), currency_code::binary-size(2),
          country_code::binary-size(6), work_code_raw::binary-size(9),
          file_number_raw::binary-size(3), reserved::binary-size(7),
          audit_print_id_raw::binary-size(7), user_data_raw::binary-size(26)>>,
        opts
      )
      when is_list(opts) do
    strict? = Keyword.get(opts, :strict, true)
    date_opts = Keyword.take(opts, [:pivot, :century])

    with {:ok, processing_date} <- parse_date(proc_date_raw, date_opts),
         :ok <- validate_receiver_id(receiver_id),
         :ok <- validate_reserved(receiver_reserved, :receiver_reserved, strict?),
         :ok <- validate_currency_code(currency_code),
         :ok <- validate_country_code(country_code),
         :ok <- validate_charset(work_code_raw, :work_code),
         :ok <- validate_work_code(work_code_raw, strict?),
         {:ok, file_number} <- parse_optional_uint(file_number_raw, :file_number),
         :ok <- validate_reserved(reserved, :reserved, strict?),
         :ok <- validate_charset(audit_print_id_raw, :audit_print_id),
         :ok <- validate_charset(user_data_raw, :user_data) do
      {:ok,
       %__MODULE__{
         processing_date: processing_date,
         receiver_id: receiver_id,
         currency_code: currency_code,
         country_code: country_code,
         work_code: Charset.trim_trailing_spaces(work_code_raw),
         file_number: file_number,
         audit_print_id: Charset.trim_trailing_spaces(audit_print_id_raw),
         user_data: Charset.trim_trailing_spaces(user_data_raw)
       }}
    end
  end

  def parse(binary, _opts) when is_binary(binary) and byte_size(binary) != 80 do
    {:error,
     Error.new(
       :invalid_length,
       "UHL1 label must be exactly 80 bytes, got #{byte_size(binary)}",
       record_type: :uhl1,
       value: binary
     )}
  end

  def parse(binary, _opts) do
    {:error,
     Error.new(:invalid_label, "expected record starting with 'UHL1'",
       record_type: :uhl1,
       value: binary
     )}
  end

  @doc """
  Encodes a `%Bacs18.Labels.UHL1{}` struct into an exact 80-byte binary.
  """
  @spec encode(t(), keyword()) :: {:ok, <<_::640>>} | {:error, Error.t()}
  def encode(%__MODULE__{} = uhl1, opts \\ []) when is_list(opts) do
    strict? = Keyword.get(opts, :strict, true)

    with {:ok, proc_date} <- encode_date(uhl1.processing_date),
         :ok <- validate_receiver_id(uhl1.receiver_id),
         :ok <- validate_currency_code(uhl1.currency_code),
         :ok <- validate_country_code(uhl1.country_code),
         {:ok, work_code} <- format_text(uhl1.work_code, 9, :work_code),
         :ok <- validate_work_code(work_code, strict?),
         {:ok, file_number} <- format_optional_uint(uhl1.file_number, 3, :file_number),
         {:ok, audit_print_id} <- format_text(uhl1.audit_print_id, 7, :audit_print_id),
         {:ok, user_data} <- format_text(uhl1.user_data, 26, :user_data) do
      encoded =
        <<"UHL1", proc_date::binary-size(6), uhl1.receiver_id::binary-size(6), "    ",
          uhl1.currency_code::binary-size(2), uhl1.country_code::binary-size(6),
          work_code::binary-size(9), file_number::binary-size(3), "       ",
          audit_print_id::binary-size(7), user_data::binary-size(26)>>

      {:ok, encoded}
    end
  end

  defp parse_date(raw, opts) do
    case JulianDate.parse_optional(raw, opts) do
      {:ok, date} ->
        {:ok, date}

      {:error, err} ->
        {:error, Error.put_context(err, record_type: :uhl1, field: :processing_date)}
    end
  end

  defp encode_date(date) do
    case JulianDate.encode_optional(date) do
      {:ok, bin} ->
        {:ok, bin}

      {:error, err} ->
        {:error, Error.put_context(err, record_type: :uhl1, field: :processing_date)}
    end
  end

  defp validate_receiver_id(id) when is_binary(id) and byte_size(id) == 6 do
    if Charset.digits?(id) do
      :ok
    else
      {:error,
       Error.new(:invalid_field, "UHL1 receiver_id must be 6 ASCII digits",
         record_type: :uhl1,
         field: :receiver_id,
         value: id
       )}
    end
  end

  defp validate_receiver_id(other) do
    {:error,
     Error.new(:invalid_field, "UHL1 receiver_id must be 6 ASCII digits",
       record_type: :uhl1,
       field: :receiver_id,
       value: other
     )}
  end

  defp validate_currency_code(code) when is_binary(code) and byte_size(code) == 2 do
    if Charset.digits?(code) or Charset.all_spaces?(code) do
      :ok
    else
      {:error,
       Error.new(:invalid_field, "UHL1 currency_code must be 2 digits or 2 spaces",
         record_type: :uhl1,
         field: :currency_code,
         value: code
       )}
    end
  end

  defp validate_currency_code(other) do
    {:error,
     Error.new(:invalid_field, "UHL1 currency_code must be 2 bytes",
       record_type: :uhl1,
       field: :currency_code,
       value: other
     )}
  end

  defp validate_country_code(code) when is_binary(code) and byte_size(code) == 6 do
    if Charset.digits?(code) or Charset.all_spaces?(code) do
      :ok
    else
      {:error,
       Error.new(:invalid_field, "UHL1 country_code must be 6 digits or 6 spaces",
         record_type: :uhl1,
         field: :country_code,
         value: code
       )}
    end
  end

  defp validate_country_code(other) do
    {:error,
     Error.new(:invalid_field, "UHL1 country_code must be 6 bytes",
       record_type: :uhl1,
       field: :country_code,
       value: other
     )}
  end

  defp validate_work_code(_raw, false), do: :ok

  defp validate_work_code(raw, true) do
    if Charset.all_spaces?(raw) do
      {:error,
       Error.new(:invalid_field, "UHL1 work_code cannot be blank",
         record_type: :uhl1,
         field: :work_code,
         value: raw
       )}
    else
      :ok
    end
  end

  defp parse_optional_uint(raw, field) do
    if Charset.all_spaces?(raw) do
      {:ok, nil}
    else
      case Charset.parse_uint(raw) do
        {:ok, value} ->
          {:ok, value}

        :error ->
          {:error,
           Error.new(:invalid_field, "UHL1 #{field} must be ASCII digits or spaces",
             record_type: :uhl1,
             field: field,
             value: raw
           )}
      end
    end
  end

  defp format_optional_uint(nil, width, _field), do: {:ok, :binary.copy(<<?\s>>, width)}

  defp format_optional_uint(value, width, field) do
    case Charset.format_uint(value, width) do
      {:ok, bin} ->
        {:ok, bin}

      {:error, :overflow} ->
        {:error,
         Error.new(:overflow, "UHL1 #{field} exceeds #{width} digits",
           record_type: :uhl1,
           field: field,
           value: value
         )}

      {:error, _} ->
        {:error,
         Error.new(:invalid_field, "UHL1 #{field} must be a non-negative integer or nil",
           record_type: :uhl1,
           field: field,
           value: value
         )}
    end
  end

  defp validate_charset(bin, field) do
    if Charset.valid?(bin) do
      :ok
    else
      {:error,
       Error.new(:invalid_charset, "UHL1 #{field} contains invalid Bacs characters",
         record_type: :uhl1,
         field: field,
         value: bin
       )}
    end
  end

  defp validate_reserved(_bin, _field, false), do: :ok

  defp validate_reserved(bin, field, true) do
    if Charset.all_spaces?(bin) do
      :ok
    else
      {:error,
       Error.new(:invalid_field, "UHL1 reserved field #{field} must contain only spaces",
         record_type: :uhl1,
         field: field,
         value: bin
       )}
    end
  end

  defp format_text(value, width, field) do
    case Charset.format_text(value, width) do
      {:ok, bin} ->
        {:ok, bin}

      {:error, :too_long} ->
        {:error,
         Error.new(:invalid_length, "UHL1 #{field} exceeds #{width} bytes",
           record_type: :uhl1,
           field: field,
           value: value
         )}

      {:error, :invalid_charset} ->
        {:error,
         Error.new(:invalid_charset, "UHL1 #{field} contains invalid Bacs characters",
           record_type: :uhl1,
           field: field,
           value: value
         )}

      {:error, :invalid_type} ->
        {:error,
         Error.new(:invalid_field, "UHL1 #{field} must be a binary",
           record_type: :uhl1,
           field: field,
           value: value
         )}
    end
  end
end
