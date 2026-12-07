defmodule Bacs18.Labels.UTL1 do
  @moduledoc """
  80-byte User Trailer Label 1 (`UTL1`) control totals record.

  Records the aggregate monetary values (in pence) and item counts for all debit,
  credit, and AUDDIS DDI records between `UHL1` and `EOF1`, including any contra
  balancing entries.

  ## Wire Layout (1-based byte positions)

    * `1–4` (4): Literal `"UTL1"`
    * `5–17` (13): Total monetary value of debit items in pence (zero-padded, max `9_999_999_999_999`)
    * `18–30` (13): Total monetary value of credit items in pence (zero-padded, max `9_999_999_999_999`)
    * `31–37` (7): Count of debit items (zero-padded, max `9_999_999`)
    * `38–44` (7): Count of credit items (zero-padded, max `9_999_999`)
    * `45–51` (7): Reserved (spaces)
    * `52–58` (7): Count of AUDDIS DDI items (7 zero-padded digits, or 7 spaces if unused)
    * `59–80` (22): User / reserved (spaces)
  """

  alias Bacs18.{Charset, Error}

  @type t :: %__MODULE__{
          debit_total: non_neg_integer(),
          credit_total: non_neg_integer(),
          debit_count: non_neg_integer(),
          credit_count: non_neg_integer(),
          ddi_count: non_neg_integer() | nil,
          user_data: String.t()
        }

  defstruct debit_total: 0,
            credit_total: 0,
            debit_count: 0,
            credit_count: 0,
            ddi_count: nil,
            user_data: ""

  @doc """
  Returns `true` when `debit_total == credit_total`.
  """
  @spec balanced?(t()) :: boolean()
  def balanced?(%__MODULE__{debit_total: d, credit_total: c}), do: d == c

  @doc """
  Parses an 80-byte `UTL1` binary into `%Bacs18.Labels.UTL1{}`.
  """
  @spec parse(binary(), keyword()) :: {:ok, t()} | {:error, Error.t()}
  def parse(binary, opts \\ [])

  def parse(
        <<"UTL1", debit_total_raw::binary-size(13), credit_total_raw::binary-size(13),
          debit_count_raw::binary-size(7), credit_count_raw::binary-size(7),
          reserved::binary-size(7), ddi_count_raw::binary-size(7),
          user_data_raw::binary-size(22)>>,
        opts
      )
      when is_list(opts) do
    strict? = Keyword.get(opts, :strict, true)

    with {:ok, debit_total} <- parse_uint(debit_total_raw, :debit_total),
         {:ok, credit_total} <- parse_uint(credit_total_raw, :credit_total),
         {:ok, debit_count} <- parse_uint(debit_count_raw, :debit_count),
         {:ok, credit_count} <- parse_uint(credit_count_raw, :credit_count),
         :ok <- validate_reserved(reserved, strict?),
         {:ok, ddi_count} <- parse_optional_uint(ddi_count_raw, :ddi_count),
         :ok <- validate_charset(user_data_raw, :user_data) do
      {:ok,
       %__MODULE__{
         debit_total: debit_total,
         credit_total: credit_total,
         debit_count: debit_count,
         credit_count: credit_count,
         ddi_count: ddi_count,
         user_data: Charset.trim_trailing_spaces(user_data_raw)
       }}
    end
  end

  def parse(binary, _opts) when is_binary(binary) and byte_size(binary) != 80 do
    {:error,
     Error.new(
       :invalid_length,
       "UTL1 label must be exactly 80 bytes, got #{byte_size(binary)}",
       record_type: :utl1,
       value: binary
     )}
  end

  def parse(binary, _opts) do
    {:error,
     Error.new(:invalid_label, "expected record starting with 'UTL1'",
       record_type: :utl1,
       value: binary
     )}
  end

  @doc """
  Encodes a `%Bacs18.Labels.UTL1{}` struct into an exact 80-byte binary.
  """
  @spec encode(t()) :: {:ok, <<_::640>>} | {:error, Error.t()}
  def encode(%__MODULE__{} = utl1) do
    with {:ok, debit_total} <- format_uint(utl1.debit_total, 13, :debit_total),
         {:ok, credit_total} <- format_uint(utl1.credit_total, 13, :credit_total),
         {:ok, debit_count} <- format_uint(utl1.debit_count, 7, :debit_count),
         {:ok, credit_count} <- format_uint(utl1.credit_count, 7, :credit_count),
         {:ok, ddi_count} <- format_optional_uint(utl1.ddi_count, 7, :ddi_count),
         {:ok, user_data} <- format_text(utl1.user_data, 22, :user_data) do
      encoded =
        <<"UTL1", debit_total::binary-size(13), credit_total::binary-size(13),
          debit_count::binary-size(7), credit_count::binary-size(7), "       ",
          ddi_count::binary-size(7), user_data::binary-size(22)>>

      {:ok, encoded}
    end
  end

  defp parse_uint(raw, field) do
    case Charset.parse_uint(raw) do
      {:ok, value} ->
        {:ok, value}

      :error ->
        {:error,
         Error.new(:invalid_field, "UTL1 #{field} must contain only ASCII digits",
           record_type: :utl1,
           field: field,
           value: raw
         )}
    end
  end

  defp parse_optional_uint(raw, field) do
    if Charset.all_spaces?(raw), do: {:ok, nil}, else: parse_uint(raw, field)
  end

  defp format_uint(value, width, field) do
    case Charset.format_uint(value, width) do
      {:ok, bin} ->
        {:ok, bin}

      {:error, :overflow} ->
        {:error,
         Error.new(:overflow, "UTL1 #{field} exceeds #{width} digits",
           record_type: :utl1,
           field: field,
           value: value
         )}

      {:error, _} ->
        {:error,
         Error.new(:invalid_field, "UTL1 #{field} must be a non-negative integer",
           record_type: :utl1,
           field: field,
           value: value
         )}
    end
  end

  defp format_optional_uint(nil, width, _field), do: {:ok, :binary.copy(<<?\s>>, width)}
  defp format_optional_uint(value, width, field), do: format_uint(value, width, field)

  defp validate_reserved(_bin, false), do: :ok

  defp validate_reserved(bin, true) do
    if Charset.all_spaces?(bin) do
      :ok
    else
      {:error,
       Error.new(:invalid_field, "UTL1 reserved field must contain only spaces",
         record_type: :utl1,
         field: :reserved,
         value: bin
       )}
    end
  end

  defp validate_charset(bin, field) do
    if Charset.valid?(bin) do
      :ok
    else
      {:error,
       Error.new(:invalid_charset, "UTL1 #{field} contains invalid Bacs characters",
         record_type: :utl1,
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
         Error.new(:invalid_length, "UTL1 #{field} exceeds #{width} bytes",
           record_type: :utl1,
           field: field,
           value: value
         )}

      {:error, :invalid_charset} ->
        {:error,
         Error.new(:invalid_charset, "UTL1 #{field} contains invalid Bacs characters",
           record_type: :utl1,
           field: field,
           value: value
         )}

      {:error, :invalid_type} ->
        {:error,
         Error.new(:invalid_field, "UTL1 #{field} must be a binary",
           record_type: :utl1,
           field: field,
           value: value
         )}
    end
  end
end
