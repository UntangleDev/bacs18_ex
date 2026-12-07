defmodule Bacs18.LabelsTest do
  use ExUnit.Case, async: true

  alias Bacs18.Error
  alias Bacs18.Labels.{HDR1, HDR2, UHL1, UTL1, VOL1}

  describe "VOL1" do
    test "encodes exact 80-byte ISO 1001 / Standard 18 positions and round-trips" do
      vol1 = %VOL1{serial_number: "260042", sun: "123456", implementation_id: "BACS"}
      assert {:ok, bin} = VOL1.encode(vol1)
      assert byte_size(bin) == 80

      # 1-based byte positions converted to 0-based binary_part
      assert binary_part(bin, 0, 4) == "VOL1"
      assert binary_part(bin, 4, 6) == "260042"
      assert binary_part(bin, 10, 1) == " "
      assert binary_part(bin, 11, 20) == String.duplicate(" ", 20)
      assert binary_part(bin, 31, 6) == "BACS  "
      assert binary_part(bin, 37, 4) == "    "
      assert binary_part(bin, 41, 6) == "123456"
      assert binary_part(bin, 47, 4) == "    "
      assert binary_part(bin, 51, 28) == String.duplicate(" ", 28)
      assert binary_part(bin, 79, 1) == "1"

      assert {:ok, ^vol1} = VOL1.parse(bin)
    end

    test "supports bureau SUN prefix 'B' + 5 digits" do
      vol1 = %VOL1{serial_number: "BUR001", sun: "B12345"}
      assert {:ok, bin} = VOL1.encode(vol1)
      assert {:ok, ^vol1} = VOL1.parse(bin)
    end

    test "rejects all-zero serial in strict mode, allows when strict: false" do
      vol1 = %VOL1{serial_number: "000000", sun: "123456"}
      assert {:error, %Error{field: :serial_number}} = VOL1.encode(vol1)
      assert {:ok, bin} = VOL1.encode(vol1, strict: false)
      assert {:error, %Error{field: :serial_number}} = VOL1.parse(bin)
      assert {:ok, ^vol1} = VOL1.parse(bin, strict: false)
    end

    test "rejects wrong length, bad standard level, and dirty reserved bytes in strict mode" do
      assert {:error, %Error{reason: :invalid_length}} = VOL1.parse("VOL1SHORT")
      assert {:error, %Error{reason: :invalid_label}} = VOL1.parse(String.duplicate("X", 80))

      {:ok, valid} = VOL1.encode(%VOL1{serial_number: "000001", sun: "123456"})
      bad_level = binary_part(valid, 0, 79) <> "2"
      assert {:error, %Error{field: :standard_level}} = VOL1.parse(bad_level)

      dirty_res = binary_part(valid, 0, 15) <> "X" <> binary_part(valid, 16, 64)
      assert {:error, %Error{field: :reserved_1}} = VOL1.parse(dirty_res)
      assert {:ok, _} = VOL1.parse(dirty_res, strict: false)

      assert {:error, %Error{field: :serial_number}} =
               VOL1.encode(%VOL1{serial_number: "      ", sun: "123456"})

      assert {:error, %Error{field: :serial_number}} =
               VOL1.encode(%VOL1{serial_number: "abcdef", sun: "123456"})

      assert {:error, %Error{field: :serial_number}} =
               VOL1.encode(%VOL1{serial_number: "TOOLONG", sun: "123456"})

      assert {:error, %Error{field: :serial_number}} =
               VOL1.encode(%VOL1{serial_number: 123, sun: "123456"})

      assert {:error, %Error{field: :accessibility}} =
               VOL1.encode(%VOL1{serial_number: "000001", sun: "123456", accessibility: "X"})

      assert {:error, %Error{field: :sun}} =
               VOL1.encode(%VOL1{serial_number: "000001", sun: "BADSUN"})

      assert {:error, %Error{field: :sun}} =
               VOL1.encode(%VOL1{serial_number: "000001", sun: "1234567"})

      assert {:error, %Error{field: :sun}} =
               VOL1.encode(%VOL1{serial_number: "000001", sun: 123_456})

      assert {:ok, blank_sun} =
               VOL1.encode(%VOL1{serial_number: "000001", sun: ""}, strict: false)

      assert {:ok, %VOL1{sun: ""}} = VOL1.parse(blank_sun, strict: false)

      bad_impl = binary_part(valid, 0, 31) <> "bad!  " <> binary_part(valid, 37, 43)

      assert {:error, %Error{reason: :invalid_charset, field: :implementation_id}} =
               VOL1.parse(bad_impl)
    end
  end

  describe "HDR1 / EOF1" do
    test "encodes exact 80-byte positions, extracts SUN, and mirrors to EOF1" do
      file_id = HDR1.default_file_identifier("123456")
      assert file_id == "A123456S  1"

      hdr1 = %HDR1{
        label_id: :hdr1,
        file_identifier: file_id,
        file_set_id: "260042",
        section_number: 1,
        sequence_number: 2,
        generation_number: 7,
        generation_version: 3,
        creation_date: ~D[2026-12-07],
        expiration_date: ~D[2026-12-14],
        accessibility: "0",
        block_count: 0,
        system_code: "BACS18"
      }

      assert {:ok, "123456"} == HDR1.extract_sun(hdr1)
      assert {:ok, bin} = HDR1.encode(hdr1)
      assert byte_size(bin) == 80

      assert binary_part(bin, 0, 4) == "HDR1"
      assert binary_part(bin, 4, 17) == "A123456S  1      "
      assert binary_part(bin, 21, 6) == "260042"
      assert binary_part(bin, 27, 4) == "0001"
      assert binary_part(bin, 31, 4) == "0002"
      assert binary_part(bin, 35, 4) == "0007"
      assert binary_part(bin, 39, 2) == "03"
      assert binary_part(bin, 41, 6) == " 26341"
      assert binary_part(bin, 47, 6) == " 26348"
      assert binary_part(bin, 53, 1) == "0"
      assert binary_part(bin, 54, 6) == "000000"
      assert binary_part(bin, 60, 13) == "BACS18       "
      assert binary_part(bin, 73, 7) == "       "

      assert {:ok, ^hdr1} = HDR1.parse_hdr1(bin)
      assert {:ok, ^hdr1} = HDR1.parse(bin)
      assert {:error, %Error{reason: :invalid_label}} = HDR1.parse_eof1(bin)

      eof1 = HDR1.to_eof1(hdr1, 14)
      assert {:ok, eof_bin} = HDR1.encode(eof1)
      assert binary_part(eof_bin, 0, 4) == "EOF1"
      assert binary_part(eof_bin, 54, 6) == "000014"
      assert {:ok, ^eof1} = HDR1.parse_eof1(eof_bin)
    end

    test "supports nil generation/version and blank expiration date" do
      hdr1 = %HDR1{
        file_identifier: "CUSTOM FILE ID",
        file_set_id: "000001",
        generation_number: nil,
        generation_version: nil,
        creation_date: ~D[2026-01-15],
        expiration_date: nil
      }

      assert :error == HDR1.extract_sun(hdr1)
      assert {:ok, bin} = HDR1.encode(hdr1, blank_date: :zeros)
      assert binary_part(bin, 47, 6) == " 00000"
      assert {:ok, ^hdr1} = HDR1.parse_hdr1(bin)
    end

    test "rejects overflowing block_count" do
      eof1 = %HDR1{
        label_id: :eof1,
        file_identifier: "A123456S  1",
        file_set_id: "000001",
        creation_date: ~D[2026-01-01],
        block_count: 1_000_000
      }

      assert {:error, %Error{reason: :overflow, field: :block_count}} = HDR1.encode(eof1)
      assert {:error, %Error{reason: :invalid_length}} = HDR1.parse("HDR1SHORT")
      assert {:error, %Error{reason: :invalid_label}} = HDR1.parse(String.duplicate("Z", 80))
      assert {:error, %Error{reason: :invalid_length}} = HDR1.parse_hdr1("SHORT")

      base = %HDR1{
        file_identifier: "A123456S  1",
        file_set_id: "000001",
        creation_date: ~D[2026-01-01]
      }

      assert {:error, %Error{field: :file_identifier}} =
               HDR1.encode(%HDR1{base | file_identifier: "   "})

      assert {:error, %Error{field: :file_identifier}} =
               HDR1.encode(%HDR1{base | file_identifier: String.duplicate("A", 18)})

      assert {:error, %Error{field: :file_identifier}} =
               HDR1.encode(%HDR1{base | file_identifier: "lower"})

      assert {:error, %Error{field: :file_identifier}} =
               HDR1.encode(%HDR1{base | file_identifier: 123})

      assert {:error, %Error{field: :accessibility}} =
               HDR1.encode(%HDR1{base | accessibility: "X"})

      assert {:error, %Error{field: :section_number}} =
               HDR1.encode(%HDR1{base | section_number: -1})

      assert {:error, %Error{field: :creation_date}} =
               HDR1.encode(%HDR1{base | creation_date: "bad"})

      assert {:error, %Error{field: :expiration_date}} =
               HDR1.encode(%HDR1{base | expiration_date: "bad"})

      {:ok, valid} = HDR1.encode(base)
      bad_sec = binary_part(valid, 0, 27) <> "ABCD" <> binary_part(valid, 31, 49)
      assert {:error, %Error{field: :section_number}} = HDR1.parse_hdr1(bad_sec)

      bad_res = binary_part(valid, 0, 73) <> "XXXXXXX"
      assert {:error, %Error{field: :reserved}} = HDR1.parse_hdr1(bad_res)
      assert {:ok, _} = HDR1.parse_hdr1(bad_res, strict: false)

      bad_date = binary_part(valid, 0, 41) <> " 26999" <> binary_part(valid, 47, 33)
      assert {:error, %Error{field: :creation_date}} = HDR1.parse_hdr1(bad_date)

      bad_exp = binary_part(valid, 0, 47) <> " 26999" <> binary_part(valid, 53, 27)
      assert {:error, %Error{field: :expiration_date}} = HDR1.parse_hdr1(bad_exp)

      bad_sys = binary_part(valid, 0, 60) <> "bad!         " <> binary_part(valid, 73, 7)
      assert {:error, %Error{field: :system_code}} = HDR1.parse_hdr1(bad_sys)
    end
  end

  describe "HDR2 / EOF2" do
    test "encodes 100-byte and 106-byte labels and computes block counts" do
      hdr2_100 = HDR2.for_record_length(100)
      assert {:ok, bin} = HDR2.encode(hdr2_100)
      assert byte_size(bin) == 80
      assert binary_part(bin, 0, 15) == "HDR2F0200000100"
      assert binary_part(bin, 50, 2) == "00"
      assert {:ok, ^hdr2_100} = HDR2.parse_hdr2(bin)

      assert HDR2.records_per_block(hdr2_100) == 20
      assert HDR2.block_count_for(hdr2_100, 0) == 0
      assert HDR2.block_count_for(hdr2_100, 1) == 1
      assert HDR2.block_count_for(hdr2_100, 20) == 1
      assert HDR2.block_count_for(hdr2_100, 21) == 2

      hdr2_106 = HDR2.for_record_length(106)
      assert {:ok, bin106} = HDR2.encode(hdr2_106)
      assert binary_part(bin106, 0, 15) == "HDR2F0201400106"
      assert HDR2.records_per_block(hdr2_106) == 19
      assert HDR2.block_count_for(hdr2_106, 20) == 2

      eof2 = HDR2.to_eof2(hdr2_106)
      assert {:ok, eof_bin} = HDR2.encode(eof2)
      assert binary_part(eof_bin, 0, 4) == "EOF2"
      assert {:ok, ^eof2} = HDR2.parse_eof2(eof_bin)
    end

    test "rejects unsupported record_length, bad format, dirty reserved, and length errors" do
      assert {:error, %Error{field: :record_length}} =
               HDR2.encode(%HDR2{record_length: 80, block_length: 2000})

      assert {:error, %Error{field: :block_length}} =
               HDR2.encode(%HDR2{record_length: 100, block_length: 50})

      assert {:error, %Error{field: :record_format}} =
               HDR2.encode(%HDR2{record_format: "V"})

      assert {:error, %Error{field: :buffer_offset, reason: :overflow}} =
               HDR2.encode(%HDR2{buffer_offset: 100})

      assert {:error, %Error{field: :buffer_offset}} =
               HDR2.encode(%HDR2{buffer_offset: -1})

      assert {:ok, nil_buf} = HDR2.encode(%HDR2{buffer_offset: nil})
      assert {:ok, %HDR2{buffer_offset: nil}} = HDR2.parse(nil_buf)

      assert {:ok, %HDR2{label_id: :eof2}} =
               HDR2.parse(HDR2.to_eof2(%HDR2{}) |> HDR2.encode() |> elem(1))

      assert HDR2.records_per_block(%HDR2{block_length: 50, record_length: 100}) == 1

      assert {:error, %Error{reason: :invalid_length}} = HDR2.parse("SHORT")
      assert {:error, %Error{reason: :invalid_label}} = HDR2.parse(String.duplicate("X", 80))
      assert {:error, %Error{reason: :invalid_length}} = HDR2.parse_hdr2("SHORT")
      assert {:error, %Error{reason: :invalid_label}} = HDR2.parse_eof2(nil_buf)

      bad_bl = binary_part(nil_buf, 0, 5) <> "ABCDE" <> binary_part(nil_buf, 10, 70)
      assert {:error, %Error{field: :block_length}} = HDR2.parse_hdr2(bad_bl)

      dirty = binary_part(nil_buf, 0, 20) <> "X" <> binary_part(nil_buf, 21, 59)
      assert {:error, %Error{field: :reserved_1}} = HDR2.parse_hdr2(dirty)
      assert {:ok, _} = HDR2.parse_hdr2(dirty, strict: false)
    end
  end

  describe "UHL1" do
    test "encodes exact 80-byte positions and round-trips" do
      uhl1 = %UHL1{
        processing_date: ~D[2026-12-10],
        work_code: "1 DAILY",
        file_number: 12,
        audit_print_id: "AUD0001",
        user_data: "VCT INTERIM DIV 2026"
      }

      assert {:ok, bin} = UHL1.encode(uhl1)
      assert byte_size(bin) == 80
      assert binary_part(bin, 0, 4) == "UHL1"
      assert binary_part(bin, 4, 6) == " 26344"
      assert binary_part(bin, 10, 10) == "999999    "
      assert binary_part(bin, 20, 2) == "00"
      assert binary_part(bin, 22, 6) == "000000"
      assert binary_part(bin, 28, 9) == "1 DAILY  "
      assert binary_part(bin, 37, 3) == "012"
      assert binary_part(bin, 40, 7) == "       "
      assert binary_part(bin, 47, 7) == "AUD0001"
      assert binary_part(bin, 54, 26) == "VCT INTERIM DIV 2026      "

      assert {:ok, ^uhl1} = UHL1.parse(bin)
      refute UHL1.multi_day?(uhl1)
      assert UHL1.multi_day?(%UHL1{work_code: "4 MULTI"})
    end

    test "accepts space-filled country and currency codes emitted by some UK banks" do
      uhl1 = %UHL1{
        processing_date: ~D[2026-03-01],
        currency_code: "  ",
        country_code: "      ",
        file_number: nil
      }

      assert {:ok, bin} = UHL1.encode(uhl1)
      assert {:ok, ^uhl1} = UHL1.parse(bin)
    end

    test "rejects malformed UHL1 fields, lengths, and labels" do
      assert {:error, %Error{reason: :invalid_length}} = UHL1.parse("SHORT")
      assert {:error, %Error{reason: :invalid_label}} = UHL1.parse(String.duplicate("X", 80))

      assert {:error, %Error{field: :processing_date}} =
               UHL1.encode(%UHL1{processing_date: "bad"})

      assert {:error, %Error{field: :receiver_id}} = UHL1.encode(%UHL1{receiver_id: "ABCDEF"})
      assert {:error, %Error{field: :receiver_id}} = UHL1.encode(%UHL1{receiver_id: 999})
      assert {:error, %Error{field: :currency_code}} = UHL1.encode(%UHL1{currency_code: "GB"})
      assert {:error, %Error{field: :currency_code}} = UHL1.encode(%UHL1{currency_code: "0"})
      assert {:error, %Error{field: :country_code}} = UHL1.encode(%UHL1{country_code: "ABCDEF"})
      assert {:error, %Error{field: :country_code}} = UHL1.encode(%UHL1{country_code: "0"})
      assert {:error, %Error{field: :work_code}} = UHL1.encode(%UHL1{work_code: "   "})
      assert {:ok, blank_wc} = UHL1.encode(%UHL1{work_code: ""}, strict: false)
      assert {:ok, _} = UHL1.parse(blank_wc, strict: false)
      assert {:error, %Error{field: :work_code}} = UHL1.encode(%UHL1{work_code: "TOO LONG WORK"})
      assert {:error, %Error{field: :work_code}} = UHL1.encode(%UHL1{work_code: "lower"})
      assert {:error, %Error{field: :work_code}} = UHL1.encode(%UHL1{work_code: 123})

      assert {:error, %Error{field: :file_number, reason: :overflow}} =
               UHL1.encode(%UHL1{file_number: 1000})

      assert {:error, %Error{field: :file_number}} = UHL1.encode(%UHL1{file_number: -1})

      {:ok, valid} = UHL1.encode(%UHL1{processing_date: ~D[2026-01-01]})
      bad_date = binary_part(valid, 0, 4) <> " 26999" <> binary_part(valid, 10, 70)
      assert {:error, %Error{field: :processing_date}} = UHL1.parse(bad_date)

      bad_fn = binary_part(valid, 0, 37) <> "ABC" <> binary_part(valid, 40, 40)
      assert {:error, %Error{field: :file_number}} = UHL1.parse(bad_fn)

      bad_res = binary_part(valid, 0, 40) <> "X" <> binary_part(valid, 41, 39)
      assert {:error, %Error{field: :reserved}} = UHL1.parse(bad_res)
      assert {:ok, _} = UHL1.parse(bad_res, strict: false)

      bad_user = binary_part(valid, 0, 54) <> "bad!" <> binary_part(valid, 58, 22)
      assert {:error, %Error{field: :user_data}} = UHL1.parse(bad_user)
    end
  end

  describe "UTL1" do
    test "encodes exact 80-byte totals and optional DDI count" do
      utl1 = %UTL1{
        debit_total: 125_050,
        credit_total: 125_050,
        debit_count: 1,
        credit_count: 3,
        ddi_count: 2,
        user_data: "RUN 42"
      }

      assert UTL1.balanced?(utl1)
      assert {:ok, bin} = UTL1.encode(utl1)
      assert byte_size(bin) == 80
      assert binary_part(bin, 0, 4) == "UTL1"
      assert binary_part(bin, 4, 13) == "0000000125050"
      assert binary_part(bin, 17, 13) == "0000000125050"
      assert binary_part(bin, 30, 7) == "0000001"
      assert binary_part(bin, 37, 7) == "0000003"
      assert binary_part(bin, 44, 7) == "       "
      assert binary_part(bin, 51, 7) == "0000002"
      assert binary_part(bin, 58, 22) == "RUN 42                "

      assert {:ok, ^utl1} = UTL1.parse(bin)
    end

    test "rejects overflowing totals, negative counts, dirty reserved, and bad lengths" do
      assert {:error, %Error{reason: :overflow, field: :credit_total}} =
               UTL1.encode(%UTL1{credit_total: 10_000_000_000_000})

      assert {:error, %Error{reason: :overflow, field: :credit_count}} =
               UTL1.encode(%UTL1{credit_count: 10_000_000})

      assert {:error, %Error{field: :debit_total}} = UTL1.encode(%UTL1{debit_total: -1})

      assert {:error, %Error{field: :user_data}} =
               UTL1.encode(%UTL1{user_data: String.duplicate("A", 23)})

      assert {:error, %Error{field: :user_data}} = UTL1.encode(%UTL1{user_data: "lower"})
      assert {:error, %Error{field: :user_data}} = UTL1.encode(%UTL1{user_data: 123})

      assert {:error, %Error{reason: :invalid_length}} = UTL1.parse("SHORT")
      assert {:error, %Error{reason: :invalid_label}} = UTL1.parse(String.duplicate("X", 80))

      {:ok, valid} = UTL1.encode(%UTL1{})
      bad_tot = binary_part(valid, 0, 4) <> "-000000000001" <> binary_part(valid, 17, 63)
      assert {:error, %Error{field: :debit_total}} = UTL1.parse(bad_tot)

      bad_res = binary_part(valid, 0, 44) <> "X" <> binary_part(valid, 45, 35)
      assert {:error, %Error{field: :reserved}} = UTL1.parse(bad_res)
      assert {:ok, _} = UTL1.parse(bad_res, strict: false)

      bad_user = binary_part(valid, 0, 58) <> "bad!" <> binary_part(valid, 62, 18)
      assert {:error, %Error{field: :user_data}} = UTL1.parse(bad_user)
    end
  end
end
