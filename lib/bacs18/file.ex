defmodule Bacs18.File do
  @moduledoc """
  Represents a single logical Bacs Standard 18 file inside a submission volume:

      HDR1 -> HDR2 -> UHL1 -> [Data & Contra Records] -> EOF1 -> EOF2 -> UTL1

  Trailer labels (`eof1`, `eof2`, `utl1`) are populated when parsed from disk or
  automatically derived during generation when omitted.
  """

  alias Bacs18.Labels.{HDR1, HDR2, UHL1, UTL1}
  alias Bacs18.{Record, TransactionCode}

  @type totals :: %{
          debit_total: non_neg_integer(),
          credit_total: non_neg_integer(),
          debit_count: non_neg_integer(),
          credit_count: non_neg_integer(),
          ddi_count: non_neg_integer(),
          contra_debit_total: non_neg_integer(),
          contra_credit_total: non_neg_integer(),
          contra_debit_count: non_neg_integer(),
          contra_credit_count: non_neg_integer(),
          payment_count: non_neg_integer(),
          contra_count: non_neg_integer(),
          total_records: non_neg_integer(),
          balanced?: boolean()
        }

  @type t :: %__MODULE__{
          hdr1: HDR1.t(),
          hdr2: HDR2.t(),
          uhl1: UHL1.t(),
          records: [Record.t()],
          eof1: HDR1.t() | nil,
          eof2: HDR2.t() | nil,
          utl1: UTL1.t() | nil
        }

  @enforce_keys [:hdr1, :hdr2, :uhl1]
  defstruct [
    :hdr1,
    :hdr2,
    :uhl1,
    :eof1,
    :eof2,
    :utl1,
    records: []
  ]

  @doc """
  Returns the fixed record byte length declared in `HDR2` (`100` or `106`).
  """
  @spec record_length(t()) :: 100 | 106
  def record_length(%__MODULE__{hdr2: %HDR2{record_length: len}}), do: len

  @doc """
  Returns all non-contra data records (commercial payments, collections, and AUDDIS items).
  """
  @spec payments(t()) :: [Record.t()]
  def payments(%__MODULE__{records: records}) do
    Enum.reject(records, &Record.contra?/1)
  end

  @doc """
  Returns only the balancing `CONTRA` records in the file.
  """
  @spec contras(t()) :: [Record.t()]
  def contras(%__MODULE__{records: records}) do
    Enum.filter(records, &Record.contra?/1)
  end

  @doc """
  Returns `true` if total debits equal total credits (including contras).
  """
  @spec balanced?(t()) :: boolean()
  def balanced?(%__MODULE__{} = file), do: compute_totals(file).balanced?

  @doc """
  Computes monetary totals (in pence) and item counts across `records` in a single pass.
  """
  @spec compute_totals(t() | [Record.t()]) :: totals()
  def compute_totals(%__MODULE__{records: records}), do: compute_totals(records)

  def compute_totals(records) when is_list(records) do
    initial = %{
      debit_total: 0,
      credit_total: 0,
      debit_count: 0,
      credit_count: 0,
      ddi_count: 0,
      contra_debit_total: 0,
      contra_credit_total: 0,
      contra_debit_count: 0,
      contra_credit_count: 0,
      payment_count: 0,
      contra_count: 0,
      total_records: 0
    }

    acc = Enum.reduce(records, initial, &accumulate_record_totals/2)
    Map.put(acc, :balanced?, acc.debit_total == acc.credit_total)
  end

  defp accumulate_record_totals(%Record{} = rec, st) do
    contra? = Record.contra?(rec)

    st =
      st
      |> Map.update!(:total_records, &(&1 + 1))
      |> Map.update!(if(contra?, do: :contra_count, else: :payment_count), &(&1 + 1))

    cond do
      TransactionCode.credit?(rec.transaction_code) ->
        add_credit(st, rec.amount, contra?)

      TransactionCode.debit?(rec.transaction_code) ->
        add_debit(st, rec.amount, contra?)

      TransactionCode.auddis?(rec.transaction_code) ->
        %{st | ddi_count: st.ddi_count + 1}

      true ->
        st
    end
  end

  defp add_credit(st, amount, true) do
    %{
      st
      | credit_total: st.credit_total + amount,
        credit_count: st.credit_count + 1,
        contra_credit_total: st.contra_credit_total + amount,
        contra_credit_count: st.contra_credit_count + 1
    }
  end

  defp add_credit(st, amount, false) do
    %{st | credit_total: st.credit_total + amount, credit_count: st.credit_count + 1}
  end

  defp add_debit(st, amount, true) do
    %{
      st
      | debit_total: st.debit_total + amount,
        debit_count: st.debit_count + 1,
        contra_debit_total: st.contra_debit_total + amount,
        contra_debit_count: st.contra_debit_count + 1
    }
  end

  defp add_debit(st, amount, false) do
    %{st | debit_total: st.debit_total + amount, debit_count: st.debit_count + 1}
  end

  @doc """
  Builds a `%Bacs18.Labels.UTL1{}` trailer from the actual records in `file`.
  """
  @spec build_utl1(t(), keyword()) :: UTL1.t()
  def build_utl1(%__MODULE__{records: records, utl1: existing}, opts \\ []) do
    totals = compute_totals(records)
    user_data = Keyword.get(opts, :user_data, (existing && existing.user_data) || "")

    ddi_count =
      cond do
        totals.ddi_count > 0 -> totals.ddi_count
        Keyword.get(opts, :explicit_zero_ddi, false) -> 0
        existing && existing.ddi_count == 0 -> 0
        true -> nil
      end

    %UTL1{
      debit_total: totals.debit_total,
      credit_total: totals.credit_total,
      debit_count: totals.debit_count,
      credit_count: totals.credit_count,
      ddi_count: ddi_count,
      user_data: user_data
    }
  end
end
