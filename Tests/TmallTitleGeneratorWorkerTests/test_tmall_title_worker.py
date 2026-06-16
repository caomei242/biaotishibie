import datetime as dt
import json
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "worker"))

import tmall_title_worker as worker  # noqa: E402


class TmallTitleWorkerTests(unittest.TestCase):
    minimal_old_title = "韩系漂亮设计感上衣气质女装夏季短袖t恤"

    def _locked_title(self, old_title: str, fill: str = "夏") -> str:
        return old_title + (fill * max(0, 30 - len(old_title)))

    def test_messages_do_not_include_product_identifier(self):
        row = worker.ProductRow(
            row_number=2,
            category="女装/女士精品->T恤",
            old_title="韩系漂亮设计感上衣气质女装夏季短袖t恤",
            color="灰色",
            image_path=None,
            existing_title="",
        )

        messages = worker.build_messages(row, b"image-bytes", "image/webp")
        payload = json.dumps(messages, ensure_ascii=False)

        self.assertIn("淘宝类目", payload)
        self.assertIn("宝贝旧标题", payload)
        self.assertIn("颜色值", payload)
        self.assertIn("旧标题内容锁定", payload)
        self.assertIn("允许重排旧标题内容", payload)
        self.assertIn("领型 > 颜色 > 形容词", payload)
        self.assertNotIn("1049214596852", payload)
        self.assertNotIn("宝贝ID", payload)

    def test_missing_key_error_is_clear(self):
        with self.assertRaises(worker.WorkerUserError) as context:
            worker.require_api_key({})

        message = str(context.exception)
        self.assertIn("GRSAI_API_KEY", message)
        self.assertIn("轮换新 key", message)

    def test_invalid_api_marker_is_not_accepted_as_title(self):
        with self.assertRaises(worker.WorkerUserError):
            worker.sanitize_title("INVALID_ARGUMENT")

    def test_title_length_validation_requires_exactly_thirty(self):
        self.assertEqual(worker.validate_title("夏" * 30), "夏" * 30)

        with self.assertRaises(worker.TitleValidationError):
            worker.validate_title("夏" * 29)

        with self.assertRaises(worker.TitleValidationError):
            worker.validate_title(("夏" * 26) + "ins")

        with self.assertRaises(worker.TitleValidationError):
            worker.validate_title("夏" * 31)

    def test_title_validation_preserves_all_old_title_characters_but_allows_reorder(self):
        old_title = "韩系短袖"
        self.assertEqual(
            worker.validate_title("短袖韩系" + ("夏" * 26), locked_old_title=old_title),
            "短袖韩系" + ("夏" * 26),
        )

        with self.assertRaises(worker.TitleValidationError):
            worker.validate_title("韩系长袖" + ("夏" * 26), locked_old_title=old_title)

    def test_old_title_with_existing_forbidden_word_can_be_preserved(self):
        old_title = "针织" + ("夏" * 28)

        self.assertEqual(
            worker.validate_title(
                old_title,
                settings=worker.GenerationSettings(forbidden_words=("针织",)),
                locked_old_title=old_title,
            ),
            old_title,
        )

    def test_missing_old_title_prompt_uses_explicit_fallback(self):
        row = worker.ProductRow(
            row_number=2,
            category="女装/女士精品->T恤",
            old_title="",
            color="灰色",
            image_path=None,
            existing_title="",
        )

        messages = worker.build_messages(row, None, "application/octet-stream")
        payload = json.dumps(messages, ensure_ascii=False)

        self.assertIn("宝贝旧标题缺失", payload)
        self.assertNotIn("宝贝旧标题：", payload)
        self.assertNotIn("宝贝ID", payload)

    def test_generation_settings_default_retry_count_is_one(self):
        self.assertEqual(worker.GenerationSettings().max_retries, 1)

    def test_settings_json_loads_retry_count(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            settings_path = Path(temp_dir) / "settings.json"
            settings_path.write_text(
                json.dumps(
                    {
                        "extra_rules": "保持颜色词",
                        "forbidden_words": ["针织"],
                        "max_retries": 2,
                    },
                    ensure_ascii=False,
                ),
                encoding="utf-8",
            )

            settings = worker.GenerationSettings.from_json_file(settings_path)

            self.assertEqual(settings.extra_rules, "保持颜色词")
            self.assertEqual(settings.forbidden_words, ("针织",))
            self.assertEqual(settings.max_retries, 2)

    def test_short_title_uses_default_one_text_only_revision(self):
        row = worker.ProductRow(
            row_number=2,
            category="女装/女士精品->T恤",
            old_title="韩系短袖",
            color="灰色",
            image_path="xl/media/image1.webp",
            existing_title="",
        )
        calls = []

        def fake_client(api_key, messages):
            calls.append(messages)
            if len(calls) == 1:
                return row.old_title + ("夏" * 24)
            return self._locked_title(row.old_title)

        title = worker.generate_valid_title(
            api_key="test-key",
            row=row,
            image_data=b"image-bytes",
            image_mime="image/webp",
            title_client=fake_client,
        )

        self.assertEqual(title, self._locked_title(row.old_title))
        self.assertEqual(len(calls), 2)
        revision_payload = json.dumps(calls[1], ensure_ascii=False)
        self.assertIn("待修正标题", revision_payload)
        self.assertNotIn("image_url", revision_payload)

    def test_retry_zero_fails_without_revision(self):
        row = worker.ProductRow(
            row_number=2,
            category="女装/女士精品->T恤",
            old_title="韩系短袖",
            color="灰色",
            image_path="xl/media/image1.webp",
            existing_title="",
        )
        settings = worker.GenerationSettings(max_retries=0)
        calls = []

        def fake_client(api_key, messages):
            calls.append(messages)
            return row.old_title + ("夏" * 24)

        with self.assertRaises(worker.TitleValidationError) as context:
            worker.generate_valid_title(
                api_key="test-key",
                row=row,
                image_data=b"image-bytes",
                image_mime="image/webp",
                title_client=fake_client,
                settings=settings,
            )

        self.assertEqual(len(calls), 1)
        self.assertIn("已修正0次仍失败", str(context.exception))

    def test_retry_two_can_succeed_on_third_candidate(self):
        row = worker.ProductRow(
            row_number=2,
            category="女装/女士精品->T恤",
            old_title="韩系短袖",
            color="灰色",
            image_path="xl/media/image1.webp",
            existing_title="",
        )
        settings = worker.GenerationSettings(max_retries=2)
        calls = []
        titles = iter([
            row.old_title + ("夏" * 24),
            row.old_title + ("夏" * 25),
            self._locked_title(row.old_title),
        ])

        def fake_client(api_key, messages):
            calls.append(messages)
            return next(titles)

        title = worker.generate_valid_title(
            api_key="test-key",
            row=row,
            image_data=b"image-bytes",
            image_mime="image/webp",
            title_client=fake_client,
            settings=settings,
        )

        self.assertEqual(title, self._locked_title(row.old_title))
        self.assertEqual(len(calls), 3)
        self.assertNotIn("image_url", json.dumps(calls[1], ensure_ascii=False))
        self.assertNotIn("image_url", json.dumps(calls[2], ensure_ascii=False))

    def test_exactly_full_old_title_is_returned_without_model_call(self):
        row = worker.ProductRow(
            row_number=2,
            category="女装/女士精品->T恤",
            old_title="夏" * 30,
            color="灰色",
            image_path="xl/media/image1.webp",
            existing_title="",
        )
        calls = []

        def fake_client(api_key, messages):
            calls.append(messages)
            return "不应该调用模型"

        title = worker.generate_valid_title(
            api_key="test-key",
            row=row,
            image_data=b"image-bytes",
            image_mime="image/webp",
            title_client=fake_client,
        )

        self.assertEqual(title, "夏" * 30)
        self.assertEqual(calls, [])

    def test_overlong_old_title_fails_without_model_call(self):
        row = worker.ProductRow(
            row_number=2,
            category="女装/女士精品->T恤",
            old_title="夏" * 31,
            color="灰色",
            image_path="xl/media/image1.webp",
            existing_title="",
        )
        calls = []

        def fake_client(api_key, messages):
            calls.append(messages)
            return "不应该调用模型"

        with self.assertRaises(worker.TitleValidationError) as context:
            worker.generate_valid_title(
                api_key="test-key",
                row=row,
                image_data=b"image-bytes",
                image_mime="image/webp",
                title_client=fake_client,
            )

        self.assertIn("旧标题超过30个字", str(context.exception))
        self.assertEqual(calls, [])

    def test_custom_settings_are_added_without_product_identifier(self):
        row = worker.ProductRow(
            row_number=2,
            category="女装/女士精品->T恤",
            old_title="韩系短袖",
            color="灰色",
            image_path=None,
            existing_title="",
        )
        settings = worker.GenerationSettings(
            extra_rules="不要使用材质词，尤其不要写针织。",
            forbidden_words=("针织", "羊毛"),
        )

        messages = worker.build_messages(row, None, "application/octet-stream", settings)
        payload = json.dumps(messages, ensure_ascii=False)

        self.assertIn("不要使用材质词", payload)
        self.assertIn("禁用词：针织、羊毛", payload)
        self.assertNotIn("宝贝ID", payload)
        self.assertNotIn("1049214596852", payload)

    def test_forbidden_word_uses_text_only_revision(self):
        row = worker.ProductRow(
            row_number=2,
            category="女装/女士精品->T恤",
            old_title="韩系短袖",
            color="灰色",
            image_path="xl/media/image1.webp",
            existing_title="",
        )
        settings = worker.GenerationSettings(forbidden_words=("针织",))
        calls = []

        def fake_client(api_key, messages):
            calls.append(messages)
            if len(calls) == 1:
                return row.old_title + "针织" + ("夏" * 24)
            return self._locked_title(row.old_title)

        title = worker.generate_valid_title(
            api_key="test-key",
            row=row,
            image_data=b"image-bytes",
            image_mime="image/webp",
            title_client=fake_client,
            settings=settings,
        )

        self.assertEqual(title, self._locked_title(row.old_title))
        self.assertEqual(len(calls), 2)
        revision_payload = json.dumps(calls[1], ensure_ascii=False)
        self.assertIn("禁用词", revision_payload)
        self.assertNotIn("image_url", revision_payload)

    def test_concurrent_generation_returns_sorted_results(self):
        items = [
            worker.RowWorkItem(
                row=worker.ProductRow(row, "类目", "", "灰色", None, ""),
                image_data=None,
                image_mime="application/octet-stream",
            )
            for row in (4, 2, 3)
        ]

        def fake_client(api_key, messages):
            return "夏" * 30

        results = worker.generate_titles_concurrently(items, "test-key", fake_client, max_workers=1)

        self.assertEqual([result.row_number for result in results], [2, 3, 4])
        self.assertTrue(all(result.title == "夏" * 30 for result in results))

    def test_process_workbook_emits_progress_events(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            input_path = Path(temp_dir) / "标题测试.xlsx"
            self._write_minimal_workbook(input_path)
            events = []
            expected_title = self._locked_title(self.minimal_old_title)

            def fake_client(api_key, messages):
                return expected_title

            result = worker.process_workbook(
                input_path,
                overwrite_existing=False,
                api_key="test-key",
                title_client=fake_client,
                now=dt.datetime(2026, 5, 6, 9, 8, 7),
                max_workers=1,
                progress_callback=events.append,
            )

            self.assertEqual(result.processed, 1)
            self.assertEqual([event["event"] for event in events], ["row_started", "row_finished"])
            self.assertEqual(events[0]["row_number"], 2)
            self.assertEqual(events[1]["status"], "processed")
            self.assertEqual(events[1]["title_length"], 30)

    def test_process_workbook_writes_generated_column_without_network(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            input_path = Path(temp_dir) / "标题测试.xlsx"
            self._write_minimal_workbook(input_path)
            expected_title = self._locked_title(self.minimal_old_title)

            def fake_client(api_key, messages):
                self.assertEqual(api_key, "test-key")
                payload = json.dumps(messages, ensure_ascii=False)
                self.assertIn("女装/女士精品->T恤", payload)
                return expected_title

            result = worker.process_workbook(
                input_path,
                overwrite_existing=False,
                api_key="test-key",
                title_client=fake_client,
                now=dt.datetime(2026, 5, 6, 9, 8, 7),
            )

            self.assertEqual(result.processed, 1)
            self.assertEqual(result.skipped, 0)
            self.assertEqual(result.output_path.name, "标题测试_已生成标题_20260506-090807.xlsx")

            with zipfile.ZipFile(result.output_path) as archive:
                sheet = ET.fromstring(archive.read("xl/worksheets/sheet1.xml"))
                f2 = sheet.find(".//main:c[@r='F2']", worker.NS)
                self.assertIsNotNone(f2)
                self.assertEqual(worker.cell_text(f2, []), expected_title)

    def test_retry_exhausted_does_not_write_title(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            input_path = Path(temp_dir) / "标题测试.xlsx"
            self._write_minimal_workbook(input_path)
            settings = worker.GenerationSettings(max_retries=2)
            calls = []

            def fake_client(api_key, messages):
                calls.append(messages)
                return self.minimal_old_title + ("夏" * 8)

            result = worker.process_workbook(
                input_path,
                overwrite_existing=False,
                api_key="test-key",
                title_client=fake_client,
                now=dt.datetime(2026, 5, 6, 9, 8, 7),
                settings=settings,
            )

            self.assertEqual(len(calls), 3)
            self.assertEqual(result.processed, 0)
            self.assertEqual(result.failed, 1)
            self.assertTrue(any("已修正2次仍失败" in error for error in result.errors))

            with zipfile.ZipFile(result.output_path) as archive:
                sheet = ET.fromstring(archive.read("xl/worksheets/sheet1.xml"))
                f2 = sheet.find(".//main:c[@r='F2']", worker.NS)
                self.assertIsNone(f2)

    def test_failed_row_is_reported_without_writing_title(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            input_path = Path(temp_dir) / "标题测试.xlsx"
            self._write_minimal_workbook(input_path)
            settings = worker.GenerationSettings(forbidden_words=("针织",))

            def fake_client(api_key, messages):
                return self.minimal_old_title + "针织" + ("夏" * 9)

            result = worker.process_workbook(
                input_path,
                overwrite_existing=False,
                api_key="test-key",
                title_client=fake_client,
                now=dt.datetime(2026, 5, 6, 9, 8, 7),
                settings=settings,
            )

            self.assertEqual(result.processed, 0)
            self.assertEqual(result.failed, 1)

            with zipfile.ZipFile(result.output_path) as archive:
                sheet = ET.fromstring(archive.read("xl/worksheets/sheet1.xml"))
                f2 = sheet.find(".//main:c[@r='F2']", worker.NS)
                self.assertIsNone(f2)

    def test_retrying_output_file_skips_existing_titles_without_overwrite(self):
        with tempfile.TemporaryDirectory() as temp_dir:
            input_path = Path(temp_dir) / "标题测试.xlsx"
            self._write_minimal_workbook(input_path)
            expected_title = self._locked_title(self.minimal_old_title)

            def first_client(api_key, messages):
                return expected_title

            first = worker.process_workbook(
                input_path,
                overwrite_existing=False,
                api_key="test-key",
                title_client=first_client,
                now=dt.datetime(2026, 5, 6, 9, 8, 7),
            )

            calls = []

            def second_client(api_key, messages):
                calls.append(messages)
                return self._locked_title(self.minimal_old_title, "秋")

            second = worker.process_workbook(
                first.output_path,
                overwrite_existing=False,
                api_key="test-key",
                title_client=second_client,
                now=dt.datetime(2026, 5, 6, 9, 9, 7),
            )

            self.assertEqual(calls, [])
            self.assertEqual(second.processed, 0)
            self.assertEqual(second.skipped, 1)
            self.assertEqual(second.failed, 0)

            with zipfile.ZipFile(second.output_path) as archive:
                sheet = ET.fromstring(archive.read("xl/worksheets/sheet1.xml"))
                f2 = sheet.find(".//main:c[@r='F2']", worker.NS)
                self.assertIsNotNone(f2)
                self.assertEqual(worker.cell_text(f2, []), expected_title)

    def _write_minimal_workbook(self, path: Path):
        shared_strings = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" count="11" uniqueCount="11">
  <si><t>宝贝ID</t></si>
  <si><t>淘宝类目</t></si>
  <si><t>宝贝旧标题</t></si>
  <si><t>宝贝缩略图</t></si>
  <si><t>颜色值</t></si>
  <si><t>宝贝新标题</t></si>
  <si><t>1049214596852</t></si>
  <si><t>女装/女士精品-&gt;T恤</t></si>
  <si><t>韩系漂亮设计感上衣气质女装夏季短袖t恤</t></si>
  <si><t>=DISPIMG(&quot;ID_TEST&quot;,1)</t></si>
  <si><t>灰色</t></si>
</sst>
"""
        workbook = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
  xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
  <sheets><sheet name="Worksheet" sheetId="1" r:id="rId1"/></sheets>
</workbook>
"""
        workbook_rels = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
  <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
  <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/sharedStrings" Target="sharedStrings.xml"/>
</Relationships>
"""
        sheet = """<?xml version="1.0" encoding="UTF-8" standalone="yes"?>
<worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
  xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
  xmlns:xdr="http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing"
  xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
  xmlns:etc="http://www.wps.cn/officeDocument/2017/etCustomData">
  <dimension ref="A1:F2"/>
  <sheetData>
    <row r="1">
      <c r="A1" t="s"><v>0</v></c>
      <c r="B1" t="s"><v>1</v></c>
      <c r="C1" t="s"><v>2</v></c>
      <c r="D1" t="s"><v>3</v></c>
      <c r="E1" t="s"><v>4</v></c>
      <c r="F1" t="s"><v>5</v></c>
    </row>
    <row r="2">
      <c r="A2" t="s"><v>6</v></c>
      <c r="B2" t="s"><v>7</v></c>
      <c r="C2" t="s"><v>8</v></c>
      <c r="D2" t="str"><f>_xlfn.DISPIMG(&quot;ID_TEST&quot;,1)</f><v>9</v></c>
      <c r="E2" t="s"><v>10</v></c>
    </row>
  </sheetData>
</worksheet>
"""
        content_types = """<?xml version="1.0" encoding="UTF-8"?>
<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
  <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
  <Default Extension="xml" ContentType="application/xml"/>
  <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
  <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
  <Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/>
</Types>
"""
        with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr("[Content_Types].xml", content_types)
            archive.writestr("xl/workbook.xml", workbook)
            archive.writestr("xl/_rels/workbook.xml.rels", workbook_rels)
            archive.writestr("xl/sharedStrings.xml", shared_strings)
            archive.writestr("xl/worksheets/sheet1.xml", sheet)


if __name__ == "__main__":
    unittest.main()
