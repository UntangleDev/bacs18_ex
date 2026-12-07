defmodule Bacs18.DividendTest do
  use ExUnit.Case, async: true

  alias Bacs18.{Dividend, Error, Parser, Record, Submission}

  defp base_params(payouts, extra \\ []) do
    [
      sun: "123456",
      serial_number: "260042",
      originating_sort_code: "08-99-99",
      originating_account_number: "66374958",
      originator_name: "NORTHERN VCT PLC",
      processing_date: ~D[2026-12-15],
      creation_date: ~D[2026-12-07],
      payouts: payouts
    ]
    |> Keyword.merge(extra)
  end

  test "generates balanced Z5 dividend, Z4 interest, and 99 redemption runs" do
    payouts = [
      %{
        sort_code: "10-79-99",
        account_number: "88837491",
        name: "ALICE SMITH",
        amount: 125_050,
        reference: "DIV2026-0001"
      },
      %{
        sort_code: "18-00-02",
        account_number: "00000190",
        name: "BOB JONES",
        amount: 74_950,
        reference: "DIV2026-0002"
      }
    ]

    assert {:ok, div_bin, div_report} = Bacs18.dividend_run(base_params(payouts))
    assert div_report.transaction_code == "Z5"
    assert div_report.total_pence == 200_000
    assert div_report.total_gbp == "£2,000.00"
    assert div_report.payout_count == 2
    assert div_report.contra_count == 1
    assert div_report.balanced?
    assert div_report.record_length == 100
    assert div_report.bank_validation.passed_count == 2
    assert div_report.bank_validation.originating_checked_count == 1

    {:ok, parsed} = Parser.parse(div_bin, require_balanced: true)
    assert Enum.map(Submission.payments(parsed), & &1.transaction_code) == ["Z5", "Z5"]

    assert [%Record{transaction_code: "17", amount: 200_000, reference: "CONTRA"}] =
             Submission.contras(parsed)

    assert {:ok, int_bin, int_report} = Bacs18.interest_run(base_params(payouts))
    assert int_report.transaction_code == "Z4"
    {:ok, parsed_int} = Parser.parse(int_bin, require_balanced: true)
    assert Enum.all?(Submission.payments(parsed_int), &(&1.transaction_code == "Z4"))

    assert {:ok, red_bin, red_report} = Bacs18.redemption_run(base_params(payouts))
    assert red_report.transaction_code == "99"
    {:ok, parsed_red} = Parser.parse(red_bin, require_balanced: true)
    assert Enum.all?(Submission.payments(parsed_red), &(&1.transaction_code == "99"))
  end

  test "sanitises investor names/references when sanitise: true and rejects otherwise" do
    payouts = [
      %{
        sort_code: "10-79-99",
        account_number: "88837491",
        name: "Renée O'Connor-Smith",
        amount: 50_000,
        reference: "div/2026 (ord)"
      }
    ]

    assert {:error, errors} = Dividend.generate(base_params(payouts))
    assert Enum.any?(errors, &(&1.field == :destination_name))
    assert Enum.any?(errors, &(&1.field == :reference))

    assert {:ok, bin, _report} = Dividend.generate(base_params(payouts), sanitise: true)
    {:ok, parsed} = Parser.parse(bin, require_balanced: true)
    [payment] = Submission.payments(parsed)
    assert payment.destination_name == "RENEE OCONNOR-SMIT"
    assert payment.reference == "DIV/2026 ORD"
  end

  test "auto-normalises nonstandard UK account numbers and tallies normalised_accounts" do
    payouts = [
      %{
        # 10-digit Co-Op account normalises to 089999 / 66374958
        sort_code: "08-99-99",
        account_number: "6637495899",
        name: "COOP HOLDER",
        amount: 10_000,
        reference: "DIV-COOP-1"
      }
    ]

    assert {:ok, bin, report} = Dividend.generate(base_params(payouts))
    assert report.normalised_accounts == 1
    {:ok, parsed} = Parser.parse(bin, require_balanced: true)
    [payment] = Submission.payments(parsed)
    assert payment.destination_account_number == "66374958"
  end

  test "builds multi-day 106-byte payout files when per-payout processing_date is supplied" do
    payouts = [
      %{
        sort_code: "10-79-99",
        account_number: "88837491",
        name: "HOLDER ONE",
        amount: 10_000,
        reference: "TRANCHE-1",
        processing_date: ~D[2026-12-14]
      },
      %{
        sort_code: "18-00-02",
        account_number: "00000190",
        name: "HOLDER TWO",
        amount: 25_000,
        reference: "TRANCHE-2",
        processing_date: ~D[2026-12-16]
      }
    ]

    params = base_params(payouts, processing_date: nil)
    assert {:ok, bin, report} = Dividend.generate(params)
    assert report.record_length == 106
    assert report.contra_count == 2

    {:ok, parsed} = Parser.parse(bin, require_balanced: true)
    [file] = parsed.files
    assert file.uhl1.work_code == "4 MULTI"
    assert file.hdr2.record_length == 106
    assert file.hdr2.block_length == 2014
  end

  test "preserves original payout record_index across mixed syntax and Modcheck failures" do
    payouts = [
      # Row 1: syntax failure (amount 0)
      %{
        sort_code: "10-79-99",
        account_number: "88837491",
        name: "ZERO ROW",
        amount: 0,
        reference: "ROW-1"
      },
      # Row 2: valid syntax, failing Vocalink modulus check
      %{
        sort_code: "08-99-99",
        account_number: "66374959",
        name: "BAD MODCHECK",
        amount: 10_000,
        reference: "ROW-2"
      }
    ]

    assert {:error, errors} = Dividend.generate(base_params(payouts))
    assert Enum.any?(errors, &(&1.reason == :invalid_amount and &1.record_index == 1))
    assert Enum.any?(errors, &(&1.reason == :modulus_check_failed and &1.record_index == 2))
  end

  test "prevents contra spoofing while allowing legitimate 'CONTRACT' references" do
    spoof = [
      %{
        sort_code: "10-79-99",
        account_number: "88837491",
        name: "INVESTOR",
        amount: 10_000,
        reference: "CONTRA"
      },
      %{
        sort_code: "10-79-99",
        account_number: "88837491",
        name: "INVESTOR",
        amount: 10_000,
        reference: "CONTRA 99"
      }
    ]

    assert {:error, errors} = Dividend.generate(base_params(spoof))
    assert length(errors) == 2
    assert Enum.all?(errors, &(&1.field == :reference))

    legit = [
      %{
        sort_code: "10-79-99",
        account_number: "88837491",
        name: "INVESTOR",
        amount: 10_000,
        reference: "CONTRACT 123"
      }
    ]

    assert {:ok, _bin, _report} = Dividend.generate(base_params(legit))
  end

  test "rejects debit transaction codes and bad originating account" do
    payouts = [
      %{
        sort_code: "10-79-99",
        account_number: "88837491",
        name: "INVESTOR",
        amount: 10_000,
        reference: "REF-1"
      }
    ]

    assert {:error, [%Error{reason: :invalid_transaction_code}]} =
             Dividend.generate(base_params(payouts, transaction_code: "17"))

    assert {:error, [%Error{reason: :modulus_check_failed, field: :originating_account_number}]} =
             Dividend.generate(base_params(payouts, originating_account_number: "66374959"))
  end
end
