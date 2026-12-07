defmodule Bacs18.ValidatorTest do
  use ExUnit.Case, async: true

  alias Bacs18.{Error, Generator, Record, Submission, Validator}
  alias Bacs18.File, as: BacsFile
  alias Bacs18.Labels.{HDR1, HDR2, UHL1, UTL1, VOL1}

  defp valid_submission do
    file = %BacsFile{
      hdr1: %HDR1{
        file_identifier: HDR1.default_file_identifier("123456"),
        file_set_id: "260001",
        creation_date: ~D[2026-12-07]
      },
      hdr2: HDR2.for_record_length(100),
      uhl1: %UHL1{processing_date: ~D[2026-12-10]},
      records: [
        %Record{
          destination_sort_code: "107999",
          destination_account_number: "88837491",
          transaction_code: "Z5",
          originating_sort_code: "089999",
          originating_account_number: "66374958",
          amount: 12_500,
          originator_name: "UNTANGLE VCT",
          reference: "DIV-1",
          destination_name: "INVESTOR"
        }
      ]
    }

    {:ok, sub} = Generator.prepare(file, contra: :auto)
    sub
  end

  test "accepts a valid balanced submission" do
    assert :ok =
             Validator.validate(valid_submission(),
               require_balanced: true,
               check_block_count: :strict
             )
  end

  test "detects tampered UTL1 totals, counts, and DDI count" do
    %Submission{files: [%BacsFile{} = file]} = sub = valid_submission()

    bad_utl1 = %UTL1{
      debit_total: 1,
      credit_total: 2,
      debit_count: 9,
      credit_count: 8,
      ddi_count: 3
    }

    bad_sub = %Submission{sub | files: [%BacsFile{file | utl1: bad_utl1}]}
    assert {:error, errors} = Validator.validate(bad_sub)

    fields = Enum.map(errors, & &1.field)
    assert :debit_total in fields
    assert :credit_total in fields
    assert :debit_count in fields
    assert :credit_count in fields
    assert :ddi_count in fields
  end

  test "detects VOL1/HDR1/EOF1 and HDR2/EOF2 mismatches and block count discrepancies" do
    %Submission{
      vol1: %VOL1{} = vol1,
      files: [%BacsFile{hdr1: %HDR1{} = hdr1, eof1: %HDR1{} = eof1, eof2: %HDR2{} = eof2} = file]
    } = valid_submission()

    bad_file = %BacsFile{
      file
      | hdr1: %HDR1{hdr1 | sequence_number: 5, block_count: 2},
        eof1: %HDR1{eof1 | file_identifier: "WRONG", block_count: 99},
        eof2: %HDR2{eof2 | block_length: 1000}
    }

    bad_sub = %Submission{
      vol1: %VOL1{vol1 | serial_number: "999999"},
      files: [bad_file]
    }

    assert {:error, errors} = Validator.validate(bad_sub, check_block_count: :strict)
    reasons = Enum.map(errors, & &1.reason)
    assert :header_trailer_mismatch in reasons
    assert :block_count_mismatch in reasons
    assert :invalid_field in reasons
  end

  test "enforces require_balanced and reject_zero_payments when enabled" do
    %Submission{files: [%BacsFile{records: [%Record{} = first_rec | _]} = file]} =
      valid_submission()

    {:ok, unbalanced} =
      Generator.prepare(%BacsFile{file | records: [first_rec]}, contra: :none)

    assert :ok = Validator.validate(unbalanced)
    assert :ok = Validator.validate(hd(unbalanced.files))

    assert {:error, [%Error{reason: :unbalanced_file}]} =
             Validator.validate(unbalanced, require_balanced: true)

    zero_rec = %Record{first_rec | amount: 0}
    {:ok, zero_sub} = Generator.prepare(%BacsFile{file | records: [zero_rec]}, contra: :none)
    assert :ok = Validator.validate(zero_sub)

    assert {:error, [%Error{reason: :invalid_amount, record_index: 1}]} =
             Validator.validate(zero_sub, reject_zero_payments: true)
  end

  test "enforces max_errors cap, empty submission, and processing date consistency" do
    %Submission{
      files: [%BacsFile{uhl1: %UHL1{} = uhl1, records: [%Record{} = first_rec | _]} = file]
    } = sub = valid_submission()

    assert {:error, [%Error{reason: :empty_submission}]} =
             Validator.validate(%Submission{sub | files: []})

    bad_file = %BacsFile{
      file
      | uhl1: %UHL1{uhl1 | processing_date: nil},
        records: [%Record{first_rec | processing_date: ~D[2026-12-10]}],
        eof1: nil,
        eof2: nil,
        utl1: nil
    }

    assert {:error, capped} =
             Validator.validate(%Submission{sub | files: [bad_file]}, max_errors: 2)

    assert length(capped) == 2

    assert {:error, all} =
             Validator.validate(%Submission{sub | files: [bad_file]}, max_errors: :infinity)

    assert length(all) >= 5

    # 106-byte multi-day missing record processing_date when UHL1 date is nil
    hdr2_106 = HDR2.for_record_length(106)

    multi_missing = %BacsFile{
      file
      | hdr2: hdr2_106,
        eof2: HDR2.to_eof2(hdr2_106),
        uhl1: %UHL1{uhl1 | processing_date: nil, work_code: "4 MULTI"},
        records: [first_rec]
    }

    assert {:error, multi_errs} = Validator.validate(multi_missing, check_block_count: :ignore)
    assert Enum.any?(multi_errs, &(&1.reason == :invalid_date and &1.record_index == 1))
  end
end
