defmodule Bacs18.Submission do
  @moduledoc """
  Represents a complete Bacs Standard 18 submission volume: a single `VOL1`
  volume header label followed by one or more logical `%Bacs18.File{}` entries.

  Most corporate dividend runs contain a single logical file; bureau and
  combined runs (e.g. a `Z5` dividend batch followed by a `99` share redemption
  batch) may contain multiple sequential logical files under one `VOL1`.
  """

  alias Bacs18.File, as: BacsFile
  alias Bacs18.Labels.VOL1
  alias Bacs18.Record

  @type line_ending :: :crlf | :lf | :none

  @type t :: %__MODULE__{
          vol1: VOL1.t(),
          files: [BacsFile.t()],
          line_ending: line_ending()
        }

  @enforce_keys [:vol1, :files]
  defstruct [:vol1, :files, line_ending: :crlf]

  @doc """
  Returns all data and contra records across every logical file in the submission.
  """
  @spec records(t()) :: [Record.t()]
  def records(%__MODULE__{files: files}) do
    Enum.flat_map(files, & &1.records)
  end

  @doc """
  Returns all non-contra payment/collection/AUDDIS records across every logical file.
  """
  @spec payments(t()) :: [Record.t()]
  def payments(%__MODULE__{files: files}) do
    Enum.flat_map(files, &BacsFile.payments/1)
  end

  @doc """
  Returns all balancing `CONTRA` records across every logical file.
  """
  @spec contras(t()) :: [Record.t()]
  def contras(%__MODULE__{files: files}) do
    Enum.flat_map(files, &BacsFile.contras/1)
  end

  @doc """
  Returns an aggregate summary map across all logical files in the submission.
  """
  @spec summary(t()) :: map()
  def summary(%__MODULE__{vol1: vol1, files: files, line_ending: line_ending}) do
    initial = %{
      serial_number: vol1.serial_number,
      sun: vol1.sun,
      line_ending: line_ending,
      file_count: 0,
      total_records: 0,
      payment_count: 0,
      contra_count: 0,
      debit_total: 0,
      credit_total: 0,
      debit_count: 0,
      credit_count: 0,
      ddi_count: 0,
      balanced?: true
    }

    Enum.reduce(files, initial, fn file, acc ->
      t = BacsFile.compute_totals(file)

      %{
        acc
        | file_count: acc.file_count + 1,
          total_records: acc.total_records + t.total_records,
          payment_count: acc.payment_count + t.payment_count,
          contra_count: acc.contra_count + t.contra_count,
          debit_total: acc.debit_total + t.debit_total,
          credit_total: acc.credit_total + t.credit_total,
          debit_count: acc.debit_count + t.debit_count,
          credit_count: acc.credit_count + t.credit_count,
          ddi_count: acc.ddi_count + t.ddi_count,
          balanced?: acc.balanced? and t.balanced?
      }
    end)
  end
end
