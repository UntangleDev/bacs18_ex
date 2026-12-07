defmodule Bacs18.RecordTest do
  use ExUnit.Case, async: true

  alias Bacs18.{Error, Record}

  defp sample_dividend do
    %Record{
      destination_sort_code: "107999",
      destination_account_number: "88837491",
      account_type: "0",
      transaction_code: "Z5",
      originating_sort_code: "089999",
      originating_account_number: "66374958",
      free_format: "0000",
      amount: 100_050,
      originator_name: "UNTANGLE VCT PLC",
      reference: "DIV2026-0001",
      destination_name: "JANE SMITH"
    }
  end

  test "encodes exact 100-byte layout and round-trips losslessly" do
    rec = sample_dividend()
    assert {:ok, bin} = Record.encode(rec)
    assert byte_size(bin) == 100

    assert binary_part(bin, 0, 6) == "107999"
    assert binary_part(bin, 6, 8) == "88837491"
    assert binary_part(bin, 14, 1) == "0"
    assert binary_part(bin, 15, 2) == "Z5"
    assert binary_part(bin, 17, 6) == "089999"
    assert binary_part(bin, 23, 8) == "66374958"
    assert binary_part(bin, 31, 4) == "0000"
    assert binary_part(bin, 35, 11) == "00000100050"
    assert binary_part(bin, 46, 18) == "UNTANGLE VCT PLC  "
    assert binary_part(bin, 64, 18) == "DIV2026-0001      "
    assert binary_part(bin, 82, 18) == "JANE SMITH        "

    assert {:ok, ^rec} = Record.parse(bin)
    assert {:ok, ^rec} = Record.parse(bin, record_length: 100)
    assert {:error, %Error{reason: :invalid_length}} = Record.parse(bin, record_length: 106)
  end

  test "encodes and parses 106-byte multi-day record with processing_date" do
    rec = %Record{sample_dividend() | processing_date: ~D[2026-12-18], free_format: "/RTI"}
    assert {:ok, bin} = Record.encode(rec)
    assert byte_size(bin) == 106
    assert binary_part(bin, 31, 4) == "/RTI"
    assert binary_part(bin, 100, 6) == " 26352"

    assert {:ok, ^rec} = Record.parse(bin)
    assert {:error, %Error{field: :processing_date}} = Record.encode(rec, record_length: 100)
  end

  test "contra?/1 identifies true contras without misclassifying 'CONTRACT' references" do
    credit_contra =
      Record.build_contra(:credit, %{
        sort_code: "089999",
        account_number: "66374958",
        amount: 500_000,
        originator_name: "UNTANGLE VCT PLC"
      })

    assert credit_contra.transaction_code == "17"
    assert Record.contra?(credit_contra)
    assert Record.contra?(%Record{credit_contra | reference: "CONTRA 001"})

    debit_contra =
      Record.build_contra(:debit, %{
        sort_code: "089999",
        account_number: "66374958",
        amount: 500_000,
        originator_name: "UNTANGLE VCT PLC"
      })

    assert debit_contra.transaction_code == "99"
    assert Record.contra?(debit_contra)

    # Not a contra: starts with "CONTRA" as part of another word
    refute Record.contra?(%Record{credit_contra | reference: "CONTRACT 123"})
    # Not a contra: destination differs from originating
    refute Record.contra?(%Record{credit_contra | destination_sort_code: "107999"})
    # Not a contra: dividend code Z5
    refute Record.contra?(%Record{credit_contra | transaction_code: "Z5"})
  end

  test "enforces AUDDIS zero amount in strict mode" do
    auddis = %Record{sample_dividend() | transaction_code: "0N", amount: 0}
    assert {:ok, bin} = Record.encode(auddis)
    assert {:ok, ^auddis} = Record.parse(bin)

    bad_auddis = %Record{auddis | amount: 100}
    assert {:error, %Error{reason: :invalid_amount}} = Record.encode(bad_auddis)
    assert {:ok, bad_bin} = Record.encode(bad_auddis, strict: false)
    assert {:error, %Error{reason: :invalid_amount}} = Record.parse(bad_bin)
    assert {:ok, ^bad_auddis} = Record.parse(bad_bin, strict: false)
  end

  test "rejects signed amounts, overflow, invalid sort codes, lowercase text, and bad lengths" do
    assert {:error, %Error{reason: :overflow}} =
             Record.encode(%Record{sample_dividend() | amount: 100_000_000_000})

    assert {:error, %Error{reason: :invalid_amount}} =
             Record.encode(%Record{sample_dividend() | amount: -5})

    assert {:error, %Error{reason: :invalid_sort_code}} =
             Record.encode(%Record{sample_dividend() | destination_sort_code: "10-79-99"})

    assert {:error, %Error{reason: :invalid_account_number}} =
             Record.encode(%Record{sample_dividend() | destination_account_number: "12345"})

    assert {:error, %Error{reason: :invalid_charset}} =
             Record.encode(%Record{sample_dividend() | destination_name: "Jane Smith"})

    assert {:error, %Error{reason: :invalid_length}} =
             Record.encode(%Record{sample_dividend() | reference: String.duplicate("A", 19)})

    {:ok, valid} = Record.encode(sample_dividend())
    signed = binary_part(valid, 0, 35) <> "+0000100050" <> binary_part(valid, 46, 54)
    assert {:error, %Error{reason: :invalid_amount}} = Record.parse(signed)
    assert {:error, %Error{reason: :invalid_length}} = Record.parse("too short")
  end
end
