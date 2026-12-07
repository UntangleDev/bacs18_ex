defmodule Bacs18.BankValidatorTest do
  use ExUnit.Case, async: true

  alias Bacs18.{BankValidator, Error, Record}

  test "exposes loaded Vocalink table metadata via Modcheck" do
    info = BankValidator.table_info()
    assert is_map(info)
  end

  test "validates official Vocalink passing and failing test cases" do
    # Standard passing cases (including Exception 14 on 18-00-02)
    assert {:ok, %Modcheck.Result{valid?: true, reason: :passed}} =
             BankValidator.check_account("08-99-99", "66374958")

    assert {:ok, %Modcheck.Result{valid?: true, reason: :passed}} =
             BankValidator.check_account("107999", "88837491")

    assert {:ok, %Modcheck.Result{valid?: true, reason: :passed}} =
             BankValidator.check_account("18-00-02", "00000190")

    # Failing modulus checks
    assert {:error, %Error{reason: :modulus_check_failed, details: %{modcheck_result: res}}} =
             BankValidator.check_account("08-99-99", "66374959")

    refute res.valid?

    assert {:error, %Error{reason: :modulus_check_failed}} =
             BankValidator.check_account("20-30-99", "66831036")
  end

  test "handles unchecked sort codes and Exception 6 foreign currency accounts per policy" do
    # Absent from VALACDOS.txt
    assert {:ok, %Modcheck.Result{valid?: true, checked?: false, reason: :no_modulus_check}} =
             BankValidator.check_account("00-00-00", "12345678")

    assert {:error, %Error{reason: :unchecked_sort_code}} =
             BankValidator.check_account("00-00-00", "12345678", allow_unchecked: false)

    # Exception 6 foreign currency account
    assert {:ok,
            %Modcheck.Result{valid?: true, checked?: false, reason: :foreign_currency_account}} =
             BankValidator.check_account("200915", "41011166")

    assert {:error, %Error{reason: :foreign_currency_account}} =
             BankValidator.check_account("200915", "41011166", allow_foreign_currency: false)
  end

  test "normalises nonstandard UK account numbers (6-digit, Santander 9-digit, NatWest 10-digit)" do
    assert {:ok, {"200000", "00123456"}} = BankValidator.normalise_account("20-00-00", "123456")

    assert {:ok, {"090121", "23456789"}} =
             BankValidator.normalise_account("09-01-26", "123456789")

    assert {:ok, {"600001", "23456789"}} =
             BankValidator.normalise_account("60-00-01", "01-23456789")

    assert {:error, %Error{reason: :invalid_sort_code}} =
             BankValidator.normalise_account("bad", "12345678")
  end

  test "validate_records/2 collects all failures, deduplicates originating account, and skips contras" do
    good = %Record{
      destination_sort_code: "107999",
      destination_account_number: "88837491",
      transaction_code: "Z5",
      originating_sort_code: "089999",
      originating_account_number: "66374958",
      amount: 10_000,
      originator_name: "VCT",
      reference: "INV-1",
      destination_name: "GOOD"
    }

    bad1 = %Record{
      good
      | destination_sort_code: "089999",
        destination_account_number: "66374959",
        reference: "INV-2"
    }

    bad2 = %Record{
      good
      | destination_sort_code: "203099",
        destination_account_number: "66831036",
        reference: "INV-3"
    }

    contra =
      Record.build_contra(:credit, %{
        sort_code: "089999",
        account_number: "66374958",
        amount: 10_000,
        originator_name: "VCT"
      })

    assert {:ok, report} = BankValidator.validate_records([good, contra], include_results: true)
    assert report.passed_count == 1
    assert report.skipped_contras == 1
    assert report.originating_checked_count == 1
    assert length(report.results) == 1

    assert {:error, errors} = BankValidator.validate_records([good, bad1, bad2])
    assert length(errors) == 2
    assert Enum.map(errors, & &1.record_index) == [2, 3]
    assert Enum.map(errors, & &1.details.reference) == ["INV-2", "INV-3"]

    # Single-record validation covering both destination and originating checks
    assert {:ok, %{destination: %Modcheck.Result{}, originating: %Modcheck.Result{}}} =
             BankValidator.validate_record(good)

    assert {:ok, %{originating: nil}} =
             BankValidator.validate_record(good, check_originating: false)

    assert {:error, [%Error{field: :destination_account_number}]} =
             BankValidator.validate_record(bad1)

    bad_orig = %Record{good | originating_account_number: "66374959"}

    assert {:error, [%Error{field: :originating_account_number}]} =
             BankValidator.validate_record(bad_orig)

    bad_both = %Record{bad1 | originating_account_number: "66374959"}
    assert {:error, errs_both} = BankValidator.validate_record(bad_both)
    assert length(errs_both) == 2

    # Unchecked and foreign currency tally + max_errors cap
    unchecked = %Record{
      good
      | destination_sort_code: "000000",
        destination_account_number: "12345678"
    }

    fx = %Record{good | destination_sort_code: "200915", destination_account_number: "41011166"}
    assert {:ok, rep} = BankValidator.validate_records([good, unchecked, fx])
    assert rep.passed_count == 1
    assert rep.unchecked_count == 1
    assert rep.foreign_currency_count == 1

    assert {:error, capped} = BankValidator.validate_records([bad1, bad2], max_errors: 1)
    assert length(capped) == 1
    assert {:error, all} = BankValidator.validate_records([bad1, bad2], max_errors: :infinity)
    assert length(all) == 2

    assert {:error, %Error{reason: :invalid_account_number}} =
             BankValidator.check_account("08-99-99", "bad")
  end
end
