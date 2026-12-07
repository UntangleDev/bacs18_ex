defmodule Bacs18.BankValidator do
  @moduledoc """
  UK bank account modulus checking powered by `Modcheck` (Vocalink / Pay.UK
  specification v9.20, lock-free `:persistent_term` tables).

  Validates sort code and account number pairs before generating Bacs payout
  files or after parsing incoming submissions, collecting every failing row in a
  single batch report rather than aborting on the first invalid investor account.
  """

  alias Bacs18.Error
  alias Bacs18.File, as: BacsFile
  alias Bacs18.{Record, Submission}

  @default_max_errors 1_000

  @type option ::
          {:normalise, boolean()}
          | {:strip_formatting, boolean()}
          | {:bank, :natwest | :cooperative | :leeds_building_society | :santander | nil}
          | {:table, Modcheck.Table.t()}
          | {:allow_unchecked, boolean()}
          | {:allow_foreign_currency, boolean()}
          | {:check_originating, boolean()}
          | {:check_contras, boolean()}
          | {:include_results, boolean()}
          | {:max_errors, pos_integer() | :infinity}

  @type report :: %{
          checked_count: non_neg_integer(),
          passed_count: non_neg_integer(),
          unchecked_count: non_neg_integer(),
          foreign_currency_count: non_neg_integer(),
          originating_checked_count: non_neg_integer(),
          skipped_contras: non_neg_integer(),
          results: [
            %{record_index: pos_integer(), reference: String.t(), result: Modcheck.Result.t()}
          ]
        }

  @doc """
  Returns metadata for the active default Vocalink table cached by `Modcheck`.
  """
  @spec table_info() :: map()
  defdelegate table_info(), to: Modcheck

  @doc """
  Normalises a sort code and account number using `Modcheck.normalise/3`
  (Vocalink Section 2.1.2: strips formatting, zero-pads 6/7-digit accounts,
  and normalises 9-digit Santander and 10-digit NatWest/Co-op/Leeds BS accounts).
  """
  @spec normalise_account(term(), term(), keyword()) ::
          {:ok, {String.t(), String.t()}} | {:error, Error.t()}
  def normalise_account(sort_code, account_number, opts \\ []) when is_list(opts) do
    mod_opts = Keyword.take(opts, [:normalise, :strip_formatting, :bank])

    case Modcheck.normalise(sort_code, account_number, mod_opts) do
      {:ok, pair} -> {:ok, pair}
      {:error, %Modcheck.Error{} = err} -> {:error, map_modcheck_error(err, opts)}
    end
  end

  @doc """
  Performs a Vocalink modulus check on a single sort code and account number.

  Returns `{:ok, %Modcheck.Result{}}` when acceptable under the supplied options,
  or `{:error, %Bacs18.Error{}}` when modulus checking fails, input is malformed,
  or a strict policy rejects an unchecked / foreign currency account.

  ## Options

    * `:normalise` (`boolean()`, default: `true`) - applies Vocalink Section 2.1.2
      nonstandard account normalisation.
    * `:strip_formatting` (`boolean()`, default: `true`) - strips spaces, tabs,
      and hyphens prior to validation.
    * `:bank` - optional bank hint for 9/10-digit nonstandard accounts.
    * `:table` (`%Modcheck.Table{}`) - optional isolated Vocalink table.
    * `:allow_unchecked` (`boolean()`, default: `true`) - per Vocalink Section 2.2.1,
      sort codes absent from `VALACDOS.txt` are presumed valid when `true`; set to
      `false` to fail with `:unchecked_sort_code`.
    * `:allow_foreign_currency` (`boolean()`, default: `true`) - Exception 6
      foreign currency accounts are presumed valid when `true`; set to `false` to
      fail with `:foreign_currency_account`.
  """
  @spec check_account(term(), term(), [option()]) ::
          {:ok, Modcheck.Result.t()} | {:error, Error.t()}
  def check_account(sort_code, account_number, opts \\ []) when is_list(opts) do
    mod_opts = Keyword.take(opts, [:normalise, :strip_formatting, :bank, :table])
    allow_unchecked? = Keyword.get(opts, :allow_unchecked, true)
    allow_fx? = Keyword.get(opts, :allow_foreign_currency, true)
    field_prefix = Keyword.get(opts, :field_prefix)

    case Modcheck.check(sort_code, account_number, mod_opts) do
      {:ok, %Modcheck.Result{reason: :passed} = result} ->
        {:ok, result}

      {:ok, %Modcheck.Result{reason: :no_modulus_check} = result} ->
        if allow_unchecked? do
          {:ok, result}
        else
          {:error,
           Error.new(
             :unchecked_sort_code,
             "sort code #{result.sort_code} is absent from Vocalink VALACDOS table",
             record_type: :record,
             field: prefixed_field(field_prefix, :sort_code),
             value: {result.sort_code, result.account_number},
             details: %{modcheck_result: result}
           )}
        end

      {:ok, %Modcheck.Result{reason: :foreign_currency_account} = result} ->
        if allow_fx? do
          {:ok, result}
        else
          {:error,
           Error.new(
             :foreign_currency_account,
             "account #{result.sort_code}/#{result.account_number} is an Exception 6 foreign currency account",
             record_type: :record,
             field: prefixed_field(field_prefix, :account_number),
             value: {result.sort_code, result.account_number},
             details: %{modcheck_result: result}
           )}
        end

      {:ok, %Modcheck.Result{valid?: false} = result} ->
        {:error,
         Error.new(
           :modulus_check_failed,
           "Vocalink modulus check failed for sort code #{result.sort_code} and account #{result.account_number}",
           record_type: :record,
           field: prefixed_field(field_prefix, :account_number),
           value: {result.sort_code, result.account_number},
           details: %{modcheck_result: result}
         )}

      {:error, %Modcheck.Error{} = err} ->
        {:error, map_modcheck_error(err, opts)}
    end
  end

  @doc """
  Validates a single `%Bacs18.Record{}` against Vocalink modulus checking tables.
  """
  @spec validate_record(Record.t(), [option()]) ::
          {:ok, %{destination: Modcheck.Result.t(), originating: Modcheck.Result.t() | nil}}
          | {:error, [Error.t()]}
  def validate_record(%Record{} = record, opts \\ []) when is_list(opts) do
    strict_record_opts =
      opts
      |> Keyword.put_new(:normalise, false)
      |> Keyword.put_new(:strip_formatting, false)

    dest_res =
      check_account(
        record.destination_sort_code,
        record.destination_account_number,
        Keyword.put(strict_record_opts, :field_prefix, :destination)
      )

    orig_res =
      if Keyword.get(opts, :check_originating, true) do
        check_account(
          record.originating_sort_code,
          record.originating_account_number,
          Keyword.put(strict_record_opts, :field_prefix, :originating)
        )
      else
        {:ok, nil}
      end

    case {dest_res, orig_res} do
      {{:ok, dest}, {:ok, orig}} -> {:ok, %{destination: dest, originating: orig}}
      {{:error, e1}, {:ok, _}} -> {:error, [e1]}
      {{:ok, _}, {:error, e2}} -> {:error, [e2]}
      {{:error, e1}, {:error, e2}} -> {:error, [e1, e2]}
    end
  end

  @doc """
  Validates a list of `%Bacs18.Record{}` entries in a single pass, deduplicating
  originating account checks and collecting all failures (up to `:max_errors`).
  """
  @spec validate_records([Record.t()], [option()]) :: {:ok, report()} | {:error, [Error.t()]}
  def validate_records(records, opts \\ []) when is_list(records) and is_list(opts) do
    check_orig? = Keyword.get(opts, :check_originating, true)
    check_contras? = Keyword.get(opts, :check_contras, false)
    include_results? = Keyword.get(opts, :include_results, false)
    max_errors = Keyword.get(opts, :max_errors, @default_max_errors)

    base_opts =
      opts
      |> Keyword.put_new(:normalise, false)
      |> Keyword.put_new(:strip_formatting, false)

    initial = %{
      checked_count: 0,
      passed_count: 0,
      unchecked_count: 0,
      foreign_currency_count: 0,
      originating_checked: MapSet.new(),
      skipped_contras: 0,
      results: [],
      errors: [],
      error_count: 0
    }

    final =
      records
      |> Enum.with_index(1)
      |> Enum.reduce(initial, fn {%Record{} = rec, idx}, st ->
        st = maybe_check_originating(st, rec, idx, check_orig?, base_opts, max_errors)

        if Record.contra?(rec) and not check_contras? do
          %{st | skipped_contras: st.skipped_contras + 1}
        else
          check_destination(st, rec, idx, base_opts, include_results?, max_errors)
        end
      end)

    case final.errors do
      [] ->
        {:ok,
         %{
           checked_count: final.checked_count,
           passed_count: final.passed_count,
           unchecked_count: final.unchecked_count,
           foreign_currency_count: final.foreign_currency_count,
           originating_checked_count: MapSet.size(final.originating_checked),
           skipped_contras: final.skipped_contras,
           results: Enum.reverse(final.results)
         }}

      errors ->
        {:error, Enum.reverse(errors)}
    end
  end

  @doc """
  Validates all bank details inside a `%Bacs18.File{}`.
  """
  @spec validate_file(BacsFile.t(), [option()]) :: {:ok, report()} | {:error, [Error.t()]}
  def validate_file(%BacsFile{records: records}, opts \\ []) do
    validate_records(records, opts)
  end

  @doc """
  Validates all bank details across every logical file in a `%Bacs18.Submission{}`.
  """
  @spec validate_submission(Submission.t(), [option()]) :: {:ok, report()} | {:error, [Error.t()]}
  def validate_submission(%Submission{} = submission, opts \\ []) do
    submission
    |> Submission.records()
    |> validate_records(opts)
  end

  defp maybe_check_originating(st, _rec, _idx, false, _opts, _max), do: st

  defp maybe_check_originating(st, rec, idx, true, opts, max_errors) do
    key = {rec.originating_sort_code, rec.originating_account_number}

    if MapSet.member?(st.originating_checked, key) do
      st
    else
      st = %{st | originating_checked: MapSet.put(st.originating_checked, key)}

      case check_account(
             rec.originating_sort_code,
             rec.originating_account_number,
             Keyword.put(opts, :field_prefix, :originating)
           ) do
        {:ok, _result} ->
          st

        {:error, err} ->
          push_error(
            st,
            Error.put_context(err, record_type: :record, record_index: idx),
            max_errors
          )
      end
    end
  end

  defp check_destination(st, rec, idx, opts, include_results?, max_errors) do
    case check_account(
           rec.destination_sort_code,
           rec.destination_account_number,
           Keyword.put(opts, :field_prefix, :destination)
         ) do
      {:ok, %Modcheck.Result{} = result} ->
        st = tally_result(st, result)

        if include_results? do
          entry = %{record_index: idx, reference: rec.reference, result: result}
          %{st | results: [entry | st.results]}
        else
          st
        end

      {:error, err} ->
        err =
          err
          |> Error.put_context(record_type: :record, record_index: idx)
          |> Map.update!(:details, &Map.put(&1, :reference, rec.reference))

        push_error(st, err, max_errors)
    end
  end

  defp tally_result(st, %Modcheck.Result{reason: :passed}) do
    %{st | checked_count: st.checked_count + 1, passed_count: st.passed_count + 1}
  end

  defp tally_result(st, %Modcheck.Result{reason: :no_modulus_check}) do
    %{st | checked_count: st.checked_count + 1, unchecked_count: st.unchecked_count + 1}
  end

  defp tally_result(st, %Modcheck.Result{reason: :foreign_currency_account}) do
    %{
      st
      | checked_count: st.checked_count + 1,
        foreign_currency_count: st.foreign_currency_count + 1
    }
  end

  defp push_error(st, err, :infinity) do
    %{st | errors: [err | st.errors], error_count: st.error_count + 1}
  end

  defp push_error(%{error_count: count} = st, _err, max) when count >= max, do: st

  defp push_error(st, err, _max) do
    %{st | errors: [err | st.errors], error_count: st.error_count + 1}
  end

  defp map_modcheck_error(%Modcheck.Error{} = err, opts) do
    prefix = Keyword.get(opts, :field_prefix)

    reason =
      case err.reason do
        :invalid_sort_code -> :invalid_sort_code
        :invalid_account_number -> :invalid_account_number
        :modulus_check_failed -> :modulus_check_failed
        _ -> :bank_validation_error
      end

    field =
      case err.field do
        :sort_code -> prefixed_field(prefix, :sort_code)
        :account_number -> prefixed_field(prefix, :account_number)
        other -> other
      end

    Error.new(reason, err.message,
      record_type: :record,
      field: field,
      value: err.value,
      details: %{modcheck_reason: err.reason}
    )
  end

  defp prefixed_field(nil, field), do: field
  defp prefixed_field(:destination, :sort_code), do: :destination_sort_code
  defp prefixed_field(:destination, :account_number), do: :destination_account_number
  defp prefixed_field(:originating, :sort_code), do: :originating_sort_code
  defp prefixed_field(:originating, :account_number), do: :originating_account_number
end
