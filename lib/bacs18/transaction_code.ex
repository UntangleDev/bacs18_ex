defmodule Bacs18.TransactionCode do
  @moduledoc """
  Official UK Bacs Standard 18 two-character transaction codes.

  ## Direct Credits (`:credit`)

    * `"99"` (`:direct_credit`) — Standard Bacs Direct Credit (general payouts,
      share redemptions/buybacks, salaries, supplier payments). Also used as the
      balancing credit contra for Direct Debit batches.
    * `"Z4"` (`:interest`) — Interest payment.
    * `"Z5"` (`:dividend`) — Dividend payment (e.g., VCT interim/final/special dividends).

  ## Direct Debits (`:debit`)

    * `"01"` (`:direct_debit_first`) — First Direct Debit collection.
    * `"17"` (`:direct_debit`) — Regular Direct Debit collection. Also used as the
      balancing debit contra for Direct Credit batches.
    * `"18"` (`:direct_debit_representation`) — Re-presented Direct Debit collection.
    * `"19"` (`:direct_debit_final`) — Final Direct Debit collection.

  ## AUDDIS Mandate Instructions (`:auddis`)

    * `"0N"` (`:auddis_new`) — New Direct Debit Instruction (DDI).
    * `"0C"` (`:auddis_cancel`) — Cancellation of a DDI.
    * `"0S"` (`:auddis_convert`) — Conversion of a manual DDI to AUDDIS.
  """

  alias Bacs18.Error

  @type code :: String.t()
  @type direction :: :credit | :debit | :auddis
  @type kind ::
          :direct_credit
          | :interest
          | :dividend
          | :direct_debit_first
          | :direct_debit
          | :direct_debit_representation
          | :direct_debit_final
          | :auddis_new
          | :auddis_cancel
          | :auddis_convert

  @type info :: %{
          code: code(),
          kind: kind(),
          direction: direction(),
          description: String.t()
        }

  @codes %{
    "99" => %{
      code: "99",
      kind: :direct_credit,
      direction: :credit,
      description: "Bacs Direct Credit / Credit Contra"
    },
    "Z4" => %{
      code: "Z4",
      kind: :interest,
      direction: :credit,
      description: "Interest Payment"
    },
    "Z5" => %{
      code: "Z5",
      kind: :dividend,
      direction: :credit,
      description: "Dividend Payment"
    },
    "01" => %{
      code: "01",
      kind: :direct_debit_first,
      direction: :debit,
      description: "Direct Debit (First Collection)"
    },
    "17" => %{
      code: "17",
      kind: :direct_debit,
      direction: :debit,
      description: "Direct Debit (Regular) / Debit Contra"
    },
    "18" => %{
      code: "18",
      kind: :direct_debit_representation,
      direction: :debit,
      description: "Direct Debit (Re-presentation)"
    },
    "19" => %{
      code: "19",
      kind: :direct_debit_final,
      direction: :debit,
      description: "Direct Debit (Final Collection)"
    },
    "0N" => %{
      code: "0N",
      kind: :auddis_new,
      direction: :auddis,
      description: "AUDDIS New Instruction"
    },
    "0C" => %{
      code: "0C",
      kind: :auddis_cancel,
      direction: :auddis,
      description: "AUDDIS Cancellation Instruction"
    },
    "0S" => %{
      code: "0S",
      kind: :auddis_convert,
      direction: :auddis,
      description: "AUDDIS Conversion Instruction"
    }
  }

  @by_kind Map.new(@codes, fn {code, %{kind: kind}} -> {kind, code} end)

  @doc """
  Returns all supported transaction codes.
  """
  @spec all() :: [code()]
  def all, do: Map.keys(@codes)

  @doc """
  Returns `true` if `code` is a recognised 2-byte Bacs Standard 18 transaction code.
  """
  @spec valid?(term()) :: boolean()
  def valid?(code) when is_binary(code), do: Map.has_key?(@codes, code)
  def valid?(_), do: false

  @doc """
  Returns metadata for a transaction code.
  """
  @spec info(code()) :: {:ok, info()} | {:error, Error.t()}
  def info(code) when is_binary(code) do
    case Map.fetch(@codes, code) do
      {:ok, meta} -> {:ok, meta}
      :error -> invalid_code_error(code)
    end
  end

  def info(other), do: invalid_code_error(other)

  @doc """
  Normalises either a 2-byte transaction code string or a symbolic kind atom
  (e.g. `:dividend` → `"Z5"`) into its canonical 2-byte code.

  ## Examples

      iex> Bacs18.TransactionCode.normalise(:dividend)
      {:ok, "Z5"}

      iex> Bacs18.TransactionCode.normalise("99")
      {:ok, "99"}
  """
  @spec normalise(code() | kind()) :: {:ok, code()} | {:error, Error.t()}
  def normalise(code) when is_binary(code) do
    if Map.has_key?(@codes, code), do: {:ok, code}, else: invalid_code_error(code)
  end

  def normalise(kind) when is_atom(kind) do
    case Map.fetch(@by_kind, kind) do
      {:ok, code} -> {:ok, code}
      :error -> invalid_code_error(kind)
    end
  end

  def normalise(other), do: invalid_code_error(other)

  @doc """
  Returns the accounting direction (`:credit`, `:debit`, or `:auddis`) of a valid code.
  """
  @spec direction(code()) :: {:ok, direction()} | {:error, Error.t()}
  def direction(code) do
    with {:ok, %{direction: dir}} <- info(code), do: {:ok, dir}
  end

  @doc """
  Returns `true` if the code represents a credit (`"99"`, `"Z4"`, `"Z5"`).
  """
  @spec credit?(term()) :: boolean()
  def credit?(code) when code in ["99", "Z4", "Z5"], do: true
  def credit?(_), do: false

  @doc """
  Returns `true` if the code represents a debit (`"01"`, `"17"`, `"18"`, `"19"`).
  """
  @spec debit?(term()) :: boolean()
  def debit?(code) when code in ["01", "17", "18", "19"], do: true
  def debit?(_), do: false

  @doc """
  Returns `true` if the code represents an AUDDIS mandate instruction (`"0N"`, `"0C"`, `"0S"`).
  """
  @spec auddis?(term()) :: boolean()
  def auddis?(code) when code in ["0N", "0C", "0S"], do: true
  def auddis?(_), do: false

  @doc """
  Returns the balancing contra transaction code for a batch direction.

    * `:credit` batch (e.g. `99`, `Z4`, `Z5` payouts) is offset by a `"17"` debit contra.
    * `:debit` batch (e.g. `01`, `17`, `18`, `19` collections) is offset by a `"99"` credit contra.

  ## Examples

      iex> Bacs18.TransactionCode.contra_code_for(:credit)
      "17"

      iex> Bacs18.TransactionCode.contra_code_for(:debit)
      "99"
  """
  @spec contra_code_for(:credit | :debit) :: code()
  def contra_code_for(:credit), do: "17"
  def contra_code_for(:debit), do: "99"

  defp invalid_code_error(value) do
    {:error,
     Error.new(
       :invalid_transaction_code,
       "unrecognised Bacs Standard 18 transaction code",
       field: :transaction_code,
       value: value
     )}
  end
end
