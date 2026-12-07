defmodule Bacs18Test do
  use ExUnit.Case, async: true

  doctest Bacs18
  doctest Bacs18.Charset
  doctest Bacs18.JulianDate
  doctest Bacs18.TransactionCode
  doctest Bacs18.Dividend

  alias Bacs18.{Error, Submission}

  @tag :tmp_dir
  test "full dividend run round-trip via disk write_file and parse_file", %{tmp_dir: tmp_dir} do
    path = Path.join(tmp_dir, "vct_div_2026.std18")

    {:ok, sub, report} =
      Bacs18.Dividend.build(
        sun: "654321",
        serial_number: "260101",
        originating_sort_code: "08-99-99",
        originating_account_number: "66374958",
        originator_name: "UNTANGLE VCT PLC",
        processing_date: ~D[2026-12-15],
        creation_date: ~D[2026-12-07],
        payouts: [
          %{
            sort_code: "10-79-99",
            account_number: "88837491",
            name: "ALICE WALKER",
            amount: 150_000,
            reference: "VCT26-0001"
          },
          %{
            sort_code: "18-00-02",
            account_number: "00000190",
            name: "BOB MARLEY",
            amount: 275_525,
            reference: "VCT26-0002"
          }
        ]
      )

    assert report.total_pence == 425_525
    assert report.total_gbp == "£4,255.25"
    assert report.payout_count == 2
    assert report.contra_count == 1
    assert report.balanced?

    assert :ok = Bacs18.write_file(sub, path, line_ending: :crlf)
    assert {:ok, parsed} = Bacs18.parse_file(path, require_balanced: true)
    assert parsed == sub

    summary = Submission.summary(parsed)
    assert summary.file_count == 1
    assert summary.payment_count == 2
    assert summary.contra_count == 1
    assert summary.credit_total == 425_525
    assert summary.debit_total == 425_525
    assert summary.balanced?

    assert {:ok, bank_report} = Bacs18.validate_bank_details(parsed)
    assert bank_report.passed_count == 2
    assert bank_report.skipped_contras == 1
    assert {:ok, _} = Bacs18.validate_bank_details(hd(parsed.files))
    assert {:ok, _} = Bacs18.validate_bank_details(Submission.records(parsed))
    assert :ok = Bacs18.validate(parsed, require_balanced: true)
    assert {:ok, iodata} = Bacs18.generate_iodata(parsed)
    assert Bacs18.generate!(parsed) == IO.iodata_to_binary(iodata)
    assert Bacs18.parse!(IO.iodata_to_binary(iodata)) == parsed
    assert Enum.count(Bacs18.stream_file(path)) == 10
  end

  test "parse!/2 and generate!/2 raise Bacs18.Error on failure" do
    assert_raise Error, ~r/\[VOL1, line 1\]/, fn ->
      Bacs18.parse!("too short")
    end

    assert_raise Error, ~r/empty_submission|zero logical files/i, fn ->
      Bacs18.generate!(%Submission{
        vol1: %Bacs18.Labels.VOL1{serial_number: "000001", sun: "123456"},
        files: []
      })
    end
  end

  test "Error.safe_preview bounds oversized binaries" do
    huge = String.duplicate("X", 10_000)
    err = Error.new(:invalid_format, "bad payload", value: huge)
    assert byte_size(err.value) < 120
    assert String.contains?(err.value, "10000 bytes")
  end

  test "check_account/3 delegates to Modcheck" do
    assert {:ok, %Modcheck.Result{valid?: true}} = Bacs18.check_account("08-99-99", "66374958")

    assert {:error, %Error{reason: :modulus_check_failed}} =
             Bacs18.check_account("08-99-99", "66374959")
  end

  test "format_pence/1 formats large amounts with exact precision" do
    assert Bacs18.format_pence(0) == "£0.00"
    assert Bacs18.format_pence(99) == "£0.99"
    assert Bacs18.format_pence(100) == "£1.00"
    assert Bacs18.format_pence(99_999_999_999) == "£999,999,999.99"
  end
end
