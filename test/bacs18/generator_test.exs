defmodule Bacs18.GeneratorTest do
  use ExUnit.Case, async: true

  alias Bacs18.{Error, Generator, Parser, Record, Submission}
  alias Bacs18.File, as: BacsFile
  alias Bacs18.Labels.{HDR1, HDR2, UHL1, UTL1}

  defp base_file(records, opts \\ []) do
    rec_len = Keyword.get(opts, :record_length, 100)

    %BacsFile{
      hdr1: %HDR1{
        file_identifier: HDR1.default_file_identifier("123456"),
        file_set_id: "260009",
        creation_date: ~D[2026-12-07]
      },
      hdr2: HDR2.for_record_length(rec_len),
      uhl1: %UHL1{
        processing_date: Keyword.get(opts, :processing_date, ~D[2026-12-10]),
        work_code: if(rec_len == 106, do: "4 MULTI", else: "1 DAILY")
      },
      records: records
    }
  end

  defp credit(amount, opts \\ []) do
    %Record{
      destination_sort_code: Keyword.get(opts, :dest_sc, "107999"),
      destination_account_number: Keyword.get(opts, :dest_acct, "88837491"),
      transaction_code: Keyword.get(opts, :code, "Z5"),
      originating_sort_code: Keyword.get(opts, :orig_sc, "089999"),
      originating_account_number: Keyword.get(opts, :orig_acct, "66374958"),
      amount: amount,
      originator_name: "UNTANGLE VCT PLC",
      reference: Keyword.get(opts, :ref, "DIV-001"),
      destination_name: "INVESTOR",
      processing_date: Keyword.get(opts, :date)
    }
  end

  test "generates directly from %Bacs18.File{} deriving VOL1 SUN from HDR1" do
    file = base_file([credit(10_000), credit(25_000)])
    assert {:ok, bin} = Generator.generate(file, contra: :auto, line_ending: :lf)
    assert {:ok, parsed} = Parser.parse(bin, require_balanced: true)

    assert parsed.vol1.sun == "123456"
    assert parsed.vol1.serial_number == "260009"
    [parsed_file] = parsed.files
    assert parsed_file.utl1.credit_total == 35_000
    assert parsed_file.utl1.debit_total == 35_000
    assert parsed_file.utl1.credit_count == 2
    assert parsed_file.utl1.debit_count == 1
    assert parsed_file.eof1.block_count == 1
  end

  test "auto-contra groups by originating account, processing date, and direction" do
    r1 = credit(10_000, date: ~D[2026-12-10], ref: "C1")
    r2 = credit(20_000, date: ~D[2026-12-10], ref: "C2")
    r3 = credit(15_000, date: ~D[2026-12-11], ref: "C3")
    r4 = credit(5_000, code: "17", date: ~D[2026-12-10], ref: "DD1")
    r5 = credit(0, code: "0N", date: ~D[2026-12-10], ref: "AUDDIS1")

    file = base_file([r1, r2, r3, r4, r5], record_length: 106, processing_date: nil)
    assert {:ok, bin} = Generator.generate(file, contra: :auto, line_ending: :crlf)
    assert {:ok, parsed} = Parser.parse(bin, require_balanced: true)

    [pf] = parsed.files
    contras = BacsFile.contras(pf)
    assert length(contras) == 3

    assert [
             %Record{transaction_code: "17", amount: 30_000, processing_date: ~D[2026-12-10]},
             %Record{transaction_code: "17", amount: 15_000, processing_date: ~D[2026-12-11]},
             %Record{transaction_code: "99", amount: 5_000, processing_date: ~D[2026-12-10]}
           ] = contras

    assert pf.utl1.ddi_count == 1
    assert pf.utl1.credit_total == 50_000
    assert pf.utl1.debit_total == 50_000
  end

  test "splits auto-generated contra when total exceeds 11-digit single-record maximum" do
    max = Record.max_amount()
    file = base_file([credit(max), credit(500)])
    assert {:ok, bin} = Generator.generate(file, contra: :auto)
    assert {:ok, parsed} = Parser.parse(bin, require_balanced: true)

    contras = Submission.contras(parsed)
    assert Enum.map(contras, & &1.amount) == [max, 500]
    assert Enum.all?(contras, &(&1.transaction_code == "17"))
  end

  test "contra: :none strips existing contras for bank-portal submissions" do
    file = base_file([credit(10_000)])
    {:ok, balanced} = Generator.prepare(file, contra: :auto)
    assert length(Submission.contras(balanced)) == 1

    {:ok, bin} = Generator.generate(balanced, contra: :none)
    {:ok, parsed} = Parser.parse(bin, require_balanced: false)
    assert Submission.contras(parsed) == []
    assert hd(parsed.files).utl1.debit_total == 0
    assert hd(parsed.files).utl1.credit_total == 10_000
  end

  test "supports block_count: :zero and recalculate_trailers: false" do
    file = base_file([credit(10_000)])
    {:ok, bin} = Generator.generate(file, contra: :auto, block_count: :zero)
    {:ok, parsed} = Parser.parse(bin, check_block_count: :lenient)
    assert hd(parsed.files).eof1.block_count == 0

    assert {:error, %Error{reason: :missing_label}} =
             Generator.generate(file, recalculate_trailers: false)

    tampered = %BacsFile{
      file
      | eof1: HDR1.to_eof1(file.hdr1, 0),
        eof2: HDR2.to_eof2(file.hdr2),
        utl1: %UTL1{debit_total: 0, credit_total: 999, debit_count: 0, credit_count: 1}
    }

    {:ok, tampered_bin} = Generator.generate(tampered, recalculate_trailers: false)
    assert {:error, %Error{reason: :total_mismatch}} = Parser.parse(tampered_bin)
  end

  test "modulus_check: true blocks generation when bank details fail Vocalink check" do
    bad = credit(10_000, dest_sc: "089999", dest_acct: "66374959")
    file = base_file([bad])

    assert {:error, %Error{reason: :modulus_check_failed}} =
             Generator.generate(file, contra: :auto, modulus_check: true)

    good = credit(10_000, dest_sc: "107999", dest_acct: "88837491")
    assert {:ok, _bin} = Generator.generate(base_file([good]), contra: :auto, modulus_check: true)
  end

  test "returns structured errors for invalid options, missing SUN, and write errors" do
    file = base_file([credit(10_000)])
    custom_file = %BacsFile{file | hdr1: %HDR1{file.hdr1 | file_identifier: "CUSTOM"}}

    assert {:error, %Error{field: :sun}} = Generator.generate(custom_file)
    assert {:ok, _bin} = Generator.generate(custom_file, sun: "123456")

    assert {:ok, _bin} =
             Generator.generate(custom_file,
               vol1: %Bacs18.Labels.VOL1{serial_number: "260009", sun: "123456"}
             )

    assert {:error, %Error{record_type: :vol1}} = Generator.generate(file, vol1: :bad)
    assert {:error, %Error{reason: :invalid_field}} = Generator.generate(file, contra: :weird)
    assert {:error, %Error{reason: :invalid_field}} = Generator.generate(file, block_count: :bad)

    assert {:error, %Error{reason: :invalid_line_ending}} =
             Generator.generate(file, line_ending: :cr)

    assert {:error, %Error{reason: :invalid_format}} = Generator.generate(:not_a_submission)

    assert {:error, %Error{reason: :missing_label, record_type: :eof2}} =
             Generator.generate(
               %BacsFile{file | eof1: HDR1.to_eof1(file.hdr1, 0)},
               recalculate_trailers: false
             )

    assert {:error, %Error{reason: :missing_label, record_type: :utl1}} =
             Generator.generate(
               %BacsFile{file | eof1: HDR1.to_eof1(file.hdr1, 0), eof2: HDR2.to_eof2(file.hdr2)},
               recalculate_trailers: false
             )

    assert {:error, %Error{reason: :file_error}} =
             Generator.write_file(file, "/nonexistent_dir_bacs18/out.std18")
  end
end
