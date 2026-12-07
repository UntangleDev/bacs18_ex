defmodule Bacs18.Labels.VOL1 do
  @moduledoc """
  80-byte Volume Header Label 1 (`VOL1`) record for Bacs Standard 18 submissions.

  ## Wire Layout (1-based byte positions)

    * `1–4` (4): Literal `"VOL1"`
    * `5–10` (6): Volume / submission serial number (non-blank, non-zero in strict mode)
    * `11` (1): Accessibility indicator (`" "` or `"0"`)
    * `12–31` (20): Reserved (spaces)
    * `32–37` (6): Reserved / implementation or bureau identifier
    * `38–41` (4): Owner ID prefix (spaces)
    * `42–47` (6): Owner ID — Service User Number (`SUN`, 6 digits, or `"B"` + 5 digits for bureaux)
    * `48–51` (4): Owner ID suffix (spaces)
    * `52–79` (28): Reserved (spaces)
    * `80` (1): Label standard level (literal `"1"`)
  """

  alias Bacs18.{Charset, Error}

  @type t :: %__MODULE__{
          serial_number: String.t(),
          sun: String.t(),
          accessibility: String.t(),
          implementation_id: String.t(),
          standard_level: String.t()
        }

  @enforce_keys [:serial_number, :sun]
  defstruct [
    :serial_number,
    :sun,
    accessibility: " ",
    implementation_id: "",
    standard_level: "1"
  ]

  @doc """
  Parses an 80-byte `VOL1` binary into `%Bacs18.Labels.VOL1{}`.

  ## Options

    * `:strict` (`boolean()`, default: `true`) - rejects all-zero serial numbers,
      blank SUNs, and non-space reserved fields.
  """
  @spec parse(binary(), keyword()) :: {:ok, t()} | {:error, Error.t()}
  def parse(binary, opts \\ [])

  def parse(
        <<"VOL1", serial_number::binary-size(6), accessibility::binary-size(1),
          reserved_1::binary-size(20), implementation_id_raw::binary-size(6),
          owner_prefix::binary-size(4), sun::binary-size(6), owner_suffix::binary-size(4),
          reserved_2::binary-size(28), standard_level::binary-size(1)>>,
        opts
      )
      when is_list(opts) do
    strict? = Keyword.get(opts, :strict, true)

    with :ok <- validate_serial(serial_number, strict?),
         :ok <- validate_accessibility(accessibility),
         :ok <- validate_reserved(reserved_1, :reserved_1, strict?),
         :ok <- validate_charset(implementation_id_raw, :implementation_id),
         :ok <- validate_reserved(owner_prefix, :owner_prefix, strict?),
         :ok <- validate_sun(sun, strict?),
         :ok <- validate_reserved(owner_suffix, :owner_suffix, strict?),
         :ok <- validate_reserved(reserved_2, :reserved_2, strict?),
         :ok <- validate_standard_level(standard_level) do
      {:ok,
       %__MODULE__{
         serial_number: Charset.trim_trailing_spaces(serial_number),
         sun: Charset.trim_trailing_spaces(sun),
         accessibility: accessibility,
         implementation_id: Charset.trim_trailing_spaces(implementation_id_raw),
         standard_level: standard_level
       }}
    end
  end

  def parse(binary, _opts) when is_binary(binary) and byte_size(binary) != 80 do
    {:error,
     Error.new(
       :invalid_length,
       "VOL1 label must be exactly 80 bytes, got #{byte_size(binary)}",
       record_type: :vol1,
       value: binary
     )}
  end

  def parse(binary, _opts) do
    {:error,
     Error.new(:invalid_label, "expected record starting with 'VOL1'",
       record_type: :vol1,
       value: binary
     )}
  end

  @spaces_4 String.duplicate(" ", 4)
  @spaces_20 String.duplicate(" ", 20)
  @spaces_28 String.duplicate(" ", 28)

  @doc """
  Encodes a `%Bacs18.Labels.VOL1{}` struct into an exact 80-byte binary.
  """
  @spec encode(t(), keyword()) :: {:ok, <<_::640>>} | {:error, Error.t()}
  def encode(%__MODULE__{} = vol1, opts \\ []) when is_list(opts) do
    strict? = Keyword.get(opts, :strict, true)

    with {:ok, serial} <- format_field(vol1.serial_number, 6, :serial_number),
         :ok <- validate_serial(serial, strict?),
         :ok <- validate_accessibility(vol1.accessibility),
         {:ok, impl_id} <- format_field(vol1.implementation_id, 6, :implementation_id),
         {:ok, sun} <- format_sun(vol1.sun, strict?),
         :ok <- validate_standard_level(vol1.standard_level) do
      encoded =
        <<"VOL1", serial::binary-size(6), vol1.accessibility::binary-size(1), @spaces_20,
          impl_id::binary-size(6), @spaces_4, sun::binary-size(6), @spaces_4, @spaces_28,
          vol1.standard_level::binary-size(1)>>

      {:ok, encoded}
    end
  end

  defp validate_serial(serial, strict?) do
    trimmed = Charset.trim_trailing_spaces(serial)

    cond do
      trimmed == "" ->
        {:error,
         Error.new(:invalid_field, "VOL1 serial number cannot be blank",
           record_type: :vol1,
           field: :serial_number,
           value: serial
         )}

      not Charset.valid?(serial) ->
        {:error,
         Error.new(:invalid_charset, "VOL1 serial number contains invalid Bacs characters",
           record_type: :vol1,
           field: :serial_number,
           value: serial
         )}

      strict? and Charset.all_zeros?(trimmed) ->
        {:error,
         Error.new(:invalid_field, "VOL1 serial number cannot be all zeros",
           record_type: :vol1,
           field: :serial_number,
           value: serial
         )}

      true ->
        :ok
    end
  end

  defp validate_accessibility(acc) when acc in [" ", "0"], do: :ok

  defp validate_accessibility(acc) do
    {:error,
     Error.new(:invalid_field, "VOL1 accessibility indicator must be ' ' or '0'",
       record_type: :vol1,
       field: :accessibility,
       value: acc
     )}
  end

  defp validate_sun(sun, strict?) do
    cond do
      Charset.digits?(sun) and byte_size(sun) == 6 ->
        :ok

      match?(<<"B", rest::binary-size(5)>> when byte_size(rest) == 5, sun) and
          Charset.digits?(binary_part(sun, 1, 5)) ->
        :ok

      not strict? and Charset.all_spaces?(sun) ->
        :ok

      true ->
        {:error,
         Error.new(
           :invalid_field,
           "VOL1 SUN must be 6 digits (or 'B' followed by 5 digits for a bureau)",
           record_type: :vol1,
           field: :sun,
           value: sun
         )}
    end
  end

  defp format_sun(sun, strict?) when is_binary(sun) do
    case Charset.format_text(sun, 6) do
      {:ok, padded} ->
        with :ok <- validate_sun(padded, strict?), do: {:ok, padded}

      {:error, _} ->
        {:error,
         Error.new(:invalid_field, "VOL1 SUN must be 6 digits",
           record_type: :vol1,
           field: :sun,
           value: sun
         )}
    end
  end

  defp format_sun(other, _strict?) do
    {:error,
     Error.new(:invalid_field, "VOL1 SUN must be a binary",
       record_type: :vol1,
       field: :sun,
       value: other
     )}
  end

  defp validate_standard_level("1"), do: :ok

  defp validate_standard_level(other) do
    {:error,
     Error.new(:invalid_field, "VOL1 label standard level must be '1'",
       record_type: :vol1,
       field: :standard_level,
       value: other
     )}
  end

  defp validate_reserved(_field, _name, false), do: :ok

  defp validate_reserved(field, name, true) do
    if Charset.all_spaces?(field) do
      :ok
    else
      {:error,
       Error.new(:invalid_field, "VOL1 reserved field #{name} must contain only spaces",
         record_type: :vol1,
         field: name,
         value: field
       )}
    end
  end

  defp validate_charset(field, name) do
    if Charset.valid?(field) do
      :ok
    else
      {:error,
       Error.new(:invalid_charset, "VOL1 field #{name} contains invalid Bacs characters",
         record_type: :vol1,
         field: name,
         value: field
       )}
    end
  end

  defp format_field(value, width, name) do
    case Charset.format_text(value, width) do
      {:ok, formatted} ->
        {:ok, formatted}

      {:error, :too_long} ->
        {:error,
         Error.new(:invalid_length, "VOL1 field #{name} exceeds #{width} bytes",
           record_type: :vol1,
           field: name,
           value: value
         )}

      {:error, :invalid_charset} ->
        {:error,
         Error.new(:invalid_charset, "VOL1 field #{name} contains invalid Bacs characters",
           record_type: :vol1,
           field: name,
           value: value
         )}

      {:error, :invalid_type} ->
        {:error,
         Error.new(:invalid_field, "VOL1 field #{name} must be a binary",
           record_type: :vol1,
           field: name,
           value: value
         )}
    end
  end
end
