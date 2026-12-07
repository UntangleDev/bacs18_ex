defmodule Bacs18 do
  @moduledoc """
  UK Bacs Standard 18 (STD18) fixed-width binary parser, validator, and generator
  in Elixir, built for VCT dividend distributions (`Z5`), interest runs (`Z4`),
  and share redemptions/buybacks (`99`).

  ## Highlights

    * **Zero off-by-one slicing**: every 80-byte ISO 1001 header/trailer label
      (`VOL1`, `HDR1`, `HDR2`, `UHL1`, `EOF1`, `EOF2`, `UTL1`) and 100/106-byte
      data record is decoded directly with Elixir binary pattern matching.
    * **All three wire formats**: seamlessly parses and emits pure contiguous
      fixed-width byte streams (`:none`), CRLF (`:crlf`), and LF (`:lf`) files,
      including multi-file volumes and multi-day 106-byte runs.
    * **Constant-memory streaming**: `stream_file/2` streams large payout files
      from disk in fixed 64 KiB binary chunks.
    * **Accounting reconciliation**: `validate/2` verifies `VOL1`/`HDR1`/`EOF1`
      and `HDR2`/`EOF2` mirroring, block counts, `UTL1` monetary totals, item
      counts, AUDDIS DDI counts, and optional double-entry balancing.
    * **Vocalink modulus checking**: integrates directly with `Modcheck`
      (Vocalink v9.20 `VALACDOS.txt` / `SCSUBTAB.txt` cached in lock-free
      `:persistent_term`) to normalise and validate investor bank details before
      emitting a payout file.

  ## Quick Start

      iex> {:ok, binary, report} =
      ...>   Bacs18.dividend_run(
      ...>     sun: "123456",
      ...>     serial_number: "260001",
      ...>     originating_sort_code: "08-99-99",
      ...>     originating_account_number: "66374958",
      ...>     originator_name: "UNTANGLE VCT PLC",
      ...>     processing_date: ~D[2026-12-10],
      ...>     creation_date: ~D[2026-12-07],
      ...>     payouts: [
      ...>       %{
      ...>         sort_code: "10-79-99",
      ...>         account_number: "88837491",
      ...>         name: "JANE SMITH",
      ...>         amount: 42_500,
      ...>         reference: "DIV2026-0001"
      ...>       }
      ...>     ]
      ...>   )
      iex> report.total_gbp
      "£425.00"
      iex> report.balanced?
      true
      iex> {:ok, submission} = Bacs18.parse(binary, require_balanced: true)
      iex> length(Bacs18.Submission.payments(submission))
      1
  """

  alias Bacs18.{BankValidator, Dividend, Error, Generator, Parser, Record, Submission, Validator}
  alias Bacs18.File, as: BacsFile

  @doc """
  Parses a Bacs Standard 18 binary into `{:ok, %Bacs18.Submission{}}` or
  `{:error, %Bacs18.Error{}}`.

  See `Bacs18.Parser.parse/2` for all options.
  """
  @spec parse(binary(), [Parser.option()]) :: {:ok, Submission.t()} | {:error, Error.t()}
  defdelegate parse(binary, opts \\ []), to: Parser

  @doc """
  Like `parse/2`, returning `%Bacs18.Submission{}` or raising `Bacs18.Error`.
  """
  @spec parse!(binary(), [Parser.option()]) :: Submission.t()
  def parse!(binary, opts \\ []) do
    case Parser.parse(binary, opts) do
      {:ok, submission} -> submission
      {:error, %Error{} = error} -> raise error
    end
  end

  @doc """
  Reads and parses a Bacs Standard 18 file from disk.
  """
  @spec parse_file(Path.t(), [Parser.option()]) :: {:ok, Submission.t()} | {:error, Error.t()}
  defdelegate parse_file(path, opts \\ []), to: Parser

  @doc """
  Streams parsed label and payment record events from disk with constant memory.
  """
  @spec stream_file(Path.t(), [Parser.option()]) :: Enumerable.t(Parser.stream_event())
  defdelegate stream_file(path, opts \\ []), to: Parser

  @doc """
  Encodes a `%Bacs18.Submission{}` or `%Bacs18.File{}` into a Bacs Standard 18 binary.

  See `Bacs18.Generator.generate/2` for all options.
  """
  @spec generate(Submission.t() | BacsFile.t(), [Generator.option()]) ::
          {:ok, binary()} | {:error, Error.t()}
  defdelegate generate(target, opts \\ []), to: Generator

  @doc """
  Like `generate/2`, returning a binary or raising `Bacs18.Error`.
  """
  @spec generate!(Submission.t() | BacsFile.t(), [Generator.option()]) :: binary()
  def generate!(target, opts \\ []) do
    case Generator.generate(target, opts) do
      {:ok, binary} -> binary
      {:error, %Error{} = error} -> raise error
    end
  end

  @doc """
  Encodes a `%Bacs18.Submission{}` or `%Bacs18.File{}` into iodata.
  """
  @spec generate_iodata(Submission.t() | BacsFile.t(), [Generator.option()]) ::
          {:ok, iodata()} | {:error, Error.t()}
  defdelegate generate_iodata(target, opts \\ []), to: Generator

  @doc """
  Encodes a `%Bacs18.Submission{}` or `%Bacs18.File{}` and writes iodata directly to `path`.
  """
  @spec write_file(Submission.t() | BacsFile.t(), Path.t(), [Generator.option()]) ::
          :ok | {:error, Error.t()}
  defdelegate write_file(target, path, opts \\ []), to: Generator

  @doc """
  Reconciles structural headers/trailers, block counts, and `UTL1` totals across
  a `%Bacs18.Submission{}` or `%Bacs18.File{}`.
  """
  @spec validate(Submission.t() | BacsFile.t(), [Validator.option()]) ::
          :ok | {:error, [Error.t()]}
  defdelegate validate(target, opts \\ []), to: Validator

  @doc """
  Performs Vocalink modulus checking on all bank accounts in a submission, file,
  or record list using `Modcheck`.
  """
  @spec validate_bank_details(Submission.t() | BacsFile.t() | [Record.t()], [
          BankValidator.option()
        ]) ::
          {:ok, BankValidator.report()} | {:error, [Error.t()]}
  def validate_bank_details(target, opts \\ [])

  def validate_bank_details(%Submission{} = sub, opts),
    do: BankValidator.validate_submission(sub, opts)

  def validate_bank_details(%BacsFile{} = file, opts),
    do: BankValidator.validate_file(file, opts)

  def validate_bank_details(records, opts) when is_list(records),
    do: BankValidator.validate_records(records, opts)

  @doc """
  Validates a single UK sort code and account number via `Modcheck`.
  """
  @spec check_account(term(), term(), [BankValidator.option()]) ::
          {:ok, Modcheck.Result.t()} | {:error, Error.t()}
  defdelegate check_account(sort_code, account_number, opts \\ []), to: BankValidator

  @doc """
  Builds, modulus-checks, balances, and encodes a VCT dividend payout file (`Z5`).

  See `Bacs18.Dividend.generate/2` for parameters and options.
  """
  @spec dividend_run(map() | keyword(), keyword()) ::
          {:ok, binary(), Dividend.report()} | {:error, [Error.t()]}
  defdelegate dividend_run(params, opts \\ []), to: Dividend, as: :generate

  @doc """
  Builds, modulus-checks, balances, and encodes an interest payout file (`Z4`).
  """
  @spec interest_run(map() | keyword(), keyword()) ::
          {:ok, binary(), Dividend.report()} | {:error, [Error.t()]}
  defdelegate interest_run(params, opts \\ []), to: Dividend, as: :generate_interest

  @doc """
  Builds, modulus-checks, balances, and encodes a share redemption/buyback payout file (`99`).
  """
  @spec redemption_run(map() | keyword(), keyword()) ::
          {:ok, binary(), Dividend.report()} | {:error, [Error.t()]}
  defdelegate redemption_run(params, opts \\ []), to: Dividend, as: :generate_redemption

  @doc """
  Formats an integer amount in pence as an exact GBP string (e.g. `42_500` → `"£425.00"`).
  """
  @spec format_pence(non_neg_integer()) :: String.t()
  defdelegate format_pence(pence), to: Dividend
end
