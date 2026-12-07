defmodule Bacs18.Error do
  @moduledoc """
  Structured exception and error struct returned across `Bacs18` APIs.

  Previews of binary values are automatically bounded so malformed or large
  inputs cannot inflate error payloads or log lines.
  """

  @max_preview_bytes 64

  @type record_type ::
          :vol1
          | :hdr1
          | :hdr2
          | :uhl1
          | :record
          | :contra
          | :eof1
          | :eof2
          | :utl1
          | :file
          | :submission
          | :dividend
          | nil

  @type reason ::
          :invalid_format
          | :invalid_length
          | :invalid_label
          | :invalid_field
          | :invalid_charset
          | :invalid_date
          | :invalid_amount
          | :invalid_transaction_code
          | :invalid_sort_code
          | :invalid_account_number
          | :invalid_line_ending
          | :unexpected_eof
          | :trailing_data
          | :missing_label
          | :empty_submission
          | :header_trailer_mismatch
          | :block_count_mismatch
          | :total_mismatch
          | :count_mismatch
          | :unbalanced_file
          | :overflow
          | :modulus_check_failed
          | :unchecked_sort_code
          | :foreign_currency_account
          | :bank_validation_error
          | :file_error

  @type t :: %__MODULE__{
          reason: reason(),
          message: String.t(),
          record_type: record_type(),
          line: pos_integer() | nil,
          record_index: pos_integer() | nil,
          byte_offset: non_neg_integer() | nil,
          field: atom() | nil,
          value: term(),
          details: map()
        }

  defexception [
    :reason,
    :message,
    :record_type,
    :line,
    :record_index,
    :byte_offset,
    :field,
    :value,
    details: %{}
  ]

  @doc """
  Builds a new `%Bacs18.Error{}` struct.

  Binary `:value` entries longer than #{@max_preview_bytes} bytes are truncated
  for safe diagnostic display.
  """
  @spec new(reason(), String.t(), keyword()) :: t()
  def new(reason, message, opts \\ []) when is_atom(reason) and is_binary(message) do
    %__MODULE__{
      reason: reason,
      message: message,
      record_type: Keyword.get(opts, :record_type),
      line: Keyword.get(opts, :line),
      record_index: Keyword.get(opts, :record_index),
      byte_offset: Keyword.get(opts, :byte_offset),
      field: Keyword.get(opts, :field),
      value: safe_preview(Keyword.get(opts, :value)),
      details: Keyword.get(opts, :details, %{})
    }
  end

  @doc """
  Attaches location metadata (`:line`, `:record_index`, `:byte_offset`, `:record_type`)
  to an existing error without clobbering fields already set unless overridden.
  """
  @spec put_context(t(), keyword()) :: t()
  def put_context(%__MODULE__{} = error, opts) when is_list(opts) do
    %__MODULE__{
      error
      | record_type: Keyword.get(opts, :record_type, error.record_type),
        line: Keyword.get(opts, :line, error.line),
        record_index: Keyword.get(opts, :record_index, error.record_index),
        byte_offset: Keyword.get(opts, :byte_offset, error.byte_offset),
        field: Keyword.get(opts, :field, error.field)
    }
  end

  @doc """
  Formats a binary or term safely with bounded byte length for diagnostics.
  """
  @spec safe_preview(term()) :: term()
  def safe_preview(binary) when is_binary(binary) and byte_size(binary) > @max_preview_bytes do
    <<prefix::binary-size(@max_preview_bytes), _::binary>> = binary
    "#{inspect(prefix)}... (#{byte_size(binary)} bytes)"
  end

  def safe_preview(other), do: other

  @impl Exception
  def message(%__MODULE__{} = error) do
    location =
      [
        error.record_type && String.upcase(to_string(error.record_type)),
        error.line && "line #{error.line}",
        error.record_index && "record #{error.record_index}",
        error.field && "field #{error.field}"
      ]
      |> Enum.reject(&is_nil/1)

    case location do
      [] -> error.message
      parts -> "[#{Enum.join(parts, ", ")}] #{error.message}"
    end
  end
end
