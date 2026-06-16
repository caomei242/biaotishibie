#!/usr/bin/env python3
"""Generate Tmall titles for WPS/Excel xlsx workbooks.

The worker intentionally keeps the API key outside code and files. It only reads
GRSAI_API_KEY from the environment at runtime.
"""

from __future__ import annotations

import argparse
import base64
import concurrent.futures
import dataclasses
import datetime as dt
import json
import mimetypes
import os
import posixpath
import re
import socket
import sys
import threading
import time
import urllib.error
import urllib.request
import zipfile
from collections import Counter
from pathlib import Path
from typing import Callable, Dict, Iterable, List, Optional, Tuple
import xml.etree.ElementTree as ET


API_HOST = "https://grsaiapi.com"
CHAT_COMPLETIONS_ENDPOINT = f"{API_HOST}/v1/chat/completions"
MODEL = "gemini-3-pro"
API_KEY_ENV = "GRSAI_API_KEY"
REQUEST_TIMEOUT_SECONDS = 300
MAX_WORKERS = 3
DEFAULT_MAX_RETRIES = 1
MIN_MAX_RETRIES = 0
MAX_MAX_RETRIES = 3
DEFAULT_FORBIDDEN_WORDS = ("针织", "毛衣", "羊毛", "真丝", "纯棉", "棉麻", "皮革")
SUPPLEMENT_PRIORITY = "领型 > 颜色 > 形容词"

MAIN_NS = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
REL_NS = "http://schemas.openxmlformats.org/package/2006/relationships"
OFFICE_REL_NS = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
XDR_NS = "http://schemas.openxmlformats.org/drawingml/2006/spreadsheetDrawing"
A_NS = "http://schemas.openxmlformats.org/drawingml/2006/main"
ETC_NS = "http://www.wps.cn/officeDocument/2017/etCustomData"
X14_NS = "http://schemas.microsoft.com/office/spreadsheetml/2009/9/main"
MC_NS = "http://schemas.openxmlformats.org/markup-compatibility/2006"

M = f"{{{MAIN_NS}}}"
R = f"{{{OFFICE_REL_NS}}}"
XDR = f"{{{XDR_NS}}}"
A = f"{{{A_NS}}}"

NS = {
    "main": MAIN_NS,
    "rel": REL_NS,
    "r": OFFICE_REL_NS,
    "xdr": XDR_NS,
    "a": A_NS,
    "etc": ETC_NS,
    "x14": X14_NS,
    "mc": MC_NS,
}

ET.register_namespace("", MAIN_NS)
for prefix in ("r", "xdr", "a", "etc", "x14", "mc"):
    ET.register_namespace(prefix, NS[prefix])

DISPIMG_RE = re.compile(r'DISPIMG\("([^"]+)"', re.IGNORECASE)
CELL_REF_RE = re.compile(r"^([A-Z]+)([0-9]+)$")
INVALID_TITLE_MARKERS = {
    "INVALID_ARGUMENT",
    "BAD_REQUEST",
    "INTERNAL",
    "ERROR",
}


class WorkerUserError(RuntimeError):
    """A clear, user-facing error that should not include secrets."""


class TitleValidationError(WorkerUserError):
    """Raised when model output is not an exactly 30-character title."""


def normalize_max_retries(value: object) -> int:
    try:
        retries = int(value)
    except (TypeError, ValueError) as error:
        raise WorkerUserError("max_retries 必须是 0 到 3 的整数。") from error

    if retries < MIN_MAX_RETRIES or retries > MAX_MAX_RETRIES:
        raise WorkerUserError("max_retries 必须在 0 到 3 之间。")
    return retries


@dataclasses.dataclass(frozen=True)
class GenerationSettings:
    extra_rules: str = ""
    forbidden_words: Tuple[str, ...] = DEFAULT_FORBIDDEN_WORDS
    max_retries: int = DEFAULT_MAX_RETRIES

    def __post_init__(self) -> None:
        object.__setattr__(self, "max_retries", normalize_max_retries(self.max_retries))

    @classmethod
    def from_json_file(cls, path: Optional[Path]) -> "GenerationSettings":
        if path is None:
            return cls()
        if not path.is_file():
            raise WorkerUserError(f"找不到配置文件：{path}")

        try:
            payload = json.loads(path.read_text(encoding="utf-8"))
        except json.JSONDecodeError as error:
            raise WorkerUserError(f"配置文件不是有效 JSON：{path}") from error

        if not isinstance(payload, dict):
            raise WorkerUserError("配置文件必须是 JSON object。")

        extra_rules = str(payload.get("extra_rules", payload.get("extraRules", ""))).strip()
        raw_forbidden_words = payload.get("forbidden_words", payload.get("forbiddenWords", DEFAULT_FORBIDDEN_WORDS))
        if not isinstance(raw_forbidden_words, list):
            raise WorkerUserError("配置文件 forbidden_words 必须是数组。")

        forbidden_words = tuple(
            str(word).strip()
            for word in raw_forbidden_words
            if str(word).strip()
        )
        raw_max_retries = payload.get("max_retries", payload.get("maxRetries", DEFAULT_MAX_RETRIES))
        return cls(extra_rules=extra_rules, forbidden_words=forbidden_words, max_retries=raw_max_retries)


@dataclasses.dataclass(frozen=True)
class ProductRow:
    row_number: int
    category: str
    old_title: str
    color: str
    image_path: Optional[str]
    existing_title: str


@dataclasses.dataclass(frozen=True)
class ProcessingResult:
    output_path: Path
    total: int
    processed: int
    skipped: int
    failed: int
    errors: List[str]
    elapsed_seconds: float

    def as_json(self) -> Dict[str, object]:
        return {
            "ok": True,
            "output_path": str(self.output_path),
            "total": self.total,
            "processed": self.processed,
            "skipped": self.skipped,
            "failed": self.failed,
            "errors": self.errors,
            "elapsed_seconds": round(self.elapsed_seconds, 2),
        }


@dataclasses.dataclass(frozen=True)
class RowWorkItem:
    row: ProductRow
    image_data: Optional[bytes]
    image_mime: str
    preflight_errors: Tuple[str, ...] = ()


@dataclasses.dataclass(frozen=True)
class RowGenerationResult:
    row_number: int
    title: Optional[str]
    status: str
    errors: Tuple[str, ...]
    elapsed_seconds: float


def column_index(column: str) -> int:
    value = 0
    for char in column:
        value = value * 26 + (ord(char) - ord("A") + 1)
    return value


def column_name(index: int) -> str:
    chars: List[str] = []
    while index:
        index, remainder = divmod(index - 1, 26)
        chars.append(chr(ord("A") + remainder))
    return "".join(reversed(chars))


def split_cell_ref(cell_ref: str) -> Tuple[int, int]:
    match = CELL_REF_RE.match(cell_ref)
    if not match:
        raise ValueError(f"Invalid cell reference: {cell_ref}")
    return column_index(match.group(1)), int(match.group(2))


def normalize_zip_path(base_dir: str, target: str) -> str:
    if target.startswith("/"):
        return target.lstrip("/")
    return posixpath.normpath(posixpath.join(base_dir, target))


def load_shared_strings(archive: zipfile.ZipFile) -> List[str]:
    if "xl/sharedStrings.xml" not in archive.namelist():
        return []

    root = ET.fromstring(archive.read("xl/sharedStrings.xml"))
    strings: List[str] = []
    for item in root.findall(f"{M}si"):
        parts = [text_node.text or "" for text_node in item.iter(f"{M}t")]
        strings.append("".join(parts))
    return strings


def cell_text(cell: Optional[ET.Element], shared_strings: List[str]) -> str:
    if cell is None:
        return ""

    cell_type = cell.get("t")
    if cell_type == "s":
        value = cell.find(f"{M}v")
        if value is None or value.text is None:
            return ""
        try:
            return shared_strings[int(value.text)]
        except (IndexError, ValueError):
            return ""

    if cell_type == "inlineStr":
        parts = [text_node.text or "" for text_node in cell.iter(f"{M}t")]
        return "".join(parts)

    value = cell.find(f"{M}v")
    return "" if value is None or value.text is None else value.text


def first_worksheet_path(archive: zipfile.ZipFile) -> str:
    workbook = ET.fromstring(archive.read("xl/workbook.xml"))
    sheet = workbook.find("main:sheets/main:sheet", NS)
    if sheet is None:
        raise WorkerUserError("工作簿里没有可处理的工作表。")

    relationship_id = sheet.get(f"{R}id")
    if not relationship_id:
        raise WorkerUserError("工作表关系缺失，无法定位 sheet XML。")

    rels = ET.fromstring(archive.read("xl/_rels/workbook.xml.rels"))
    for rel in rels.findall("rel:Relationship", NS):
        if rel.get("Id") == relationship_id:
            target = rel.get("Target")
            if target:
                return normalize_zip_path("xl", target)

    raise WorkerUserError("无法通过 workbook 关系定位第一个工作表。")


def load_cell_image_paths(archive: zipfile.ZipFile) -> Dict[str, str]:
    names = set(archive.namelist())
    if "xl/cellimages.xml" not in names or "xl/_rels/cellimages.xml.rels" not in names:
        return {}

    rels_root = ET.fromstring(archive.read("xl/_rels/cellimages.xml.rels"))
    rel_paths: Dict[str, str] = {}
    for rel in rels_root.findall("rel:Relationship", NS):
        rel_id = rel.get("Id")
        target = rel.get("Target")
        if rel_id and target:
            rel_paths[rel_id] = normalize_zip_path("xl", target)

    images_root = ET.fromstring(archive.read("xl/cellimages.xml"))
    images: Dict[str, str] = {}
    for cell_image in images_root.findall("etc:cellImage", NS):
        name_node = cell_image.find(".//xdr:cNvPr", NS)
        blip_node = cell_image.find(".//a:blip", NS)
        if name_node is None or blip_node is None:
            continue
        image_id = name_node.get("name")
        embed_id = blip_node.get(f"{R}embed")
        image_path = rel_paths.get(embed_id or "")
        if image_id and image_path:
            images[image_id] = image_path
    return images


def row_cells(row: ET.Element) -> Dict[str, ET.Element]:
    cells: Dict[str, ET.Element] = {}
    for cell in row.findall(f"{M}c"):
        ref = cell.get("r")
        if ref:
            cells[ref] = cell
    return cells


def cell_for_column(row: ET.Element, column: int) -> Optional[ET.Element]:
    row_number = row.get("r")
    if not row_number:
        return None
    return row_cells(row).get(f"{column_name(column)}{row_number}")


def formula_image_path(cell: Optional[ET.Element], image_paths: Dict[str, str]) -> Optional[str]:
    if cell is None:
        return None
    formula = cell.find(f"{M}f")
    formula_text = "" if formula is None or formula.text is None else formula.text
    match = DISPIMG_RE.search(formula_text)
    if not match:
        return None
    return image_paths.get(match.group(1))


def header_columns(sheet_root: ET.Element, shared_strings: List[str]) -> Dict[str, int]:
    header_row = sheet_root.find("main:sheetData/main:row[@r='1']", NS)
    if header_row is None:
        raise WorkerUserError("第一行表头缺失，无法识别同格式表格。")

    headers: Dict[str, int] = {}
    for cell in header_row.findall(f"{M}c"):
        ref = cell.get("r")
        if not ref:
            continue
        col, _ = split_cell_ref(ref)
        label = cell_text(cell, shared_strings).strip()
        if label:
            headers[label] = col
    return headers


def extract_product_rows(
    sheet_root: ET.Element,
    shared_strings: List[str],
    image_paths: Dict[str, str],
) -> List[ProductRow]:
    headers = header_columns(sheet_root, shared_strings)
    category_col = headers.get("淘宝类目")
    old_title_col = headers.get("宝贝旧标题")
    image_col = headers.get("宝贝缩略图")
    color_col = headers.get("颜色值")
    new_title_col = 6

    missing = [
        name
        for name, value in (
            ("淘宝类目", category_col),
            ("宝贝旧标题", old_title_col),
            ("宝贝缩略图", image_col),
            ("颜色值", color_col),
        )
        if value is None
    ]
    if missing:
        raise WorkerUserError("表头缺失：" + "、".join(missing))

    product_rows: List[ProductRow] = []
    for row in sheet_root.findall("main:sheetData/main:row", NS):
        row_number_text = row.get("r")
        if row_number_text is None or row_number_text == "1":
            continue
        row_number = int(row_number_text)
        category = cell_text(cell_for_column(row, category_col or 0), shared_strings).strip()
        old_title = cell_text(cell_for_column(row, old_title_col or 0), shared_strings).strip()
        color = cell_text(cell_for_column(row, color_col or 0), shared_strings).strip()
        existing_title = cell_text(cell_for_column(row, new_title_col), shared_strings).strip()
        image_path = formula_image_path(cell_for_column(row, image_col or 0), image_paths)

        if not any((category, old_title, color, image_path)):
            continue

        product_rows.append(
            ProductRow(
                row_number=row_number,
                category=category,
                old_title=old_title,
                color=color,
                image_path=image_path,
                existing_title=existing_title,
            )
        )

    return product_rows


def ensure_cell(row: ET.Element, cell_ref: str, style_from: Optional[ET.Element] = None) -> ET.Element:
    existing = row_cells(row).get(cell_ref)
    if existing is not None:
        return existing

    attributes = {"r": cell_ref}
    if style_from is not None and style_from.get("s") is not None:
        attributes["s"] = style_from.get("s") or ""
    cell = ET.Element(f"{M}c", attributes)
    row.append(cell)
    return cell


def set_inline_string(cell: ET.Element, value: str) -> None:
    for child in list(cell):
        cell.remove(child)
    cell.set("t", "inlineStr")
    inline_string = ET.SubElement(cell, f"{M}is")
    text = ET.SubElement(inline_string, f"{M}t")
    text.text = value


def ensure_output_header(sheet_root: ET.Element, shared_strings: List[str]) -> None:
    header_row = sheet_root.find("main:sheetData/main:row[@r='1']", NS)
    if header_row is None:
        raise WorkerUserError("第一行表头缺失，无法写入新标题列。")

    f1 = ensure_cell(header_row, "F1", style_from=cell_for_column(header_row, 5))
    if cell_text(f1, shared_strings).strip() != "宝贝新标题":
        set_inline_string(f1, "宝贝新标题")


def write_title_to_row(
    sheet_root: ET.Element,
    row_number: int,
    title: str,
    shared_strings: List[str],
) -> None:
    row = sheet_root.find(f"main:sheetData/main:row[@r='{row_number}']", NS)
    if row is None:
        raise WorkerUserError(f"第 {row_number} 行不存在，无法写入标题。")

    style_from = cell_for_column(row, 5)
    cell = ensure_cell(row, f"F{row_number}", style_from=style_from)
    set_inline_string(cell, title)


def update_dimension(sheet_root: ET.Element, max_row: int) -> None:
    dimension = sheet_root.find("main:dimension", NS)
    if dimension is not None:
        dimension.set("ref", f"A1:F{max_row}")

    auto_filter = sheet_root.find("main:autoFilter", NS)
    if auto_filter is not None and auto_filter.get("ref"):
        auto_filter.set("ref", f"A1:F{max_row}")


def serialize_xml(root: ET.Element) -> bytes:
    return ET.tostring(root, encoding="utf-8", xml_declaration=True, short_empty_elements=True)


def title_context_lines(row: ProductRow) -> List[str]:
    lines = [
        f"淘宝类目：{row.category or '未提供'}",
        f"颜色值：{row.color or '未提供'}",
    ]

    if row.old_title:
        lines.insert(1, f"宝贝旧标题：{row.old_title}")
    else:
        lines.insert(1, "宝贝旧标题缺失：请仅根据淘宝类目、颜色值和商品图片生成。")

    if not row.old_title and row.image_path is None:
        lines.append("旧标题和商品图片均缺失时，也不要编造品牌、材质、授权、价格或功效。")

    return lines


def old_title_lock_lines(row: ProductRow) -> List[str]:
    if not row.old_title:
        return [
            "旧标题缺失时才允许重新组织标题；仍必须正好30个字。",
        ]

    old_title = clean_title(row.old_title)
    old_length = len(old_title)
    if old_length >= 30:
        return [
            f"旧标题内容锁定：`{old_title}`。",
            f"旧标题当前{old_length}个字，已满或超过30字；不得补词，不得删减旧标题内容。",
        ]

    remaining = 30 - old_length
    return [
        f"旧标题内容锁定：`{old_title}`。",
        "最终标题必须完整保留旧标题的全部字，且每个字出现次数不能少于旧标题；允许重排旧标题内容。",
        f"旧标题当前{old_length}个字，最多只能新增{remaining}个字。",
        f"新增内容优先级：{SUPPLEMENT_PRIORITY}。",
        "先补能从旧标题或图片判断的领型；还有空间再补颜色值；仍有空间再补安全形容词。",
        "如果某一项放不下完整词，就跳过该项尝试下一项；不要为了补词删减旧标题内容。",
    ]


def settings_lines(settings: GenerationSettings) -> List[str]:
    lines: List[str] = []
    if settings.extra_rules:
        lines.append(f"用户额外规则：{settings.extra_rules}")
    if settings.forbidden_words:
        lines.append("禁用词：" + "、".join(settings.forbidden_words))
    return lines


def build_messages(
    row: ProductRow,
    image_data: Optional[bytes],
    image_mime: str,
    settings: GenerationSettings = GenerationSettings(),
) -> List[Dict[str, object]]:
    system_prompt = (
        "你是天猫商品标题生成助手。只根据用户提供的淘宝类目、宝贝旧标题、颜色值和商品图片生成标题。"
        "有宝贝旧标题时，必须完整保留旧标题全部内容且不能删减，允许重排旧标题。"
        f"新增补充词优先级是{SUPPLEMENT_PRIORITY}。"
        "标题必须正好30个字；不允许29个字；不允许31个字；不足或超过都必须修正。"
        "不得编造品牌、材质、授权、价格、功效；只返回一条标题，不要编号、解释或候选。"
    )
    user_text = "\n".join(
        title_context_lines(row)
        + old_title_lock_lines(row)
        + settings_lines(settings)
        + [
            "请生成最终标题。",
            "长度要求：最终标题必须正好30个字，不允许29个字，不允许31个字；旧标题已满30字时不要新增补充词。",
        ]
    )

    content: List[Dict[str, object]] = [{"type": "text", "text": user_text}]
    if image_data:
        encoded = base64.b64encode(image_data).decode("ascii")
        content.append(
            {
                "type": "image_url",
                "image_url": {"url": f"data:{image_mime};base64,{encoded}"},
            }
        )

    return [
        {"role": "system", "content": system_prompt},
        {"role": "user", "content": content},
    ]


def build_revision_messages(
    row: ProductRow,
    candidate_title: str,
    issue: str,
    settings: GenerationSettings = GenerationSettings(),
    attempt_number: int = 1,
    max_retries: int = DEFAULT_MAX_RETRIES,
) -> List[Dict[str, object]]:
    system_prompt = (
        "你是天猫商品标题修正助手。只根据给定信息修正标题长度。"
        "有宝贝旧标题时，必须完整保留旧标题全部内容且不能删减，允许重排旧标题。"
        f"新增补充词优先级是{SUPPLEMENT_PRIORITY}。"
        "最终标题必须正好30个字；不允许29个字；不允许31个字；不足或超过都必须修正。"
        "不得新增品牌、材质、授权、价格、功效；只返回一条标题。"
    )
    user_text = "\n".join(
        title_context_lines(row)
        + old_title_lock_lines(row)
        + settings_lines(settings)
        + [
            f"待修正标题：{candidate_title}",
            f"不合格原因：{issue}",
            f"修正次数：第{attempt_number}次，共允许{max_retries}次。",
            "请把标题修正为合规长度，不要解释。",
        ]
    )
    return [
        {"role": "system", "content": system_prompt},
        {"role": "user", "content": [{"type": "text", "text": user_text}]},
    ]


def response_content(payload: Dict[str, object]) -> str:
    choices = payload.get("choices")
    if not isinstance(choices, list) or not choices:
        raise WorkerUserError("生成服务返回为空。")

    first = choices[0]
    if not isinstance(first, dict):
        raise WorkerUserError("生成服务返回格式异常。")

    message = first.get("message")
    if not isinstance(message, dict):
        raise WorkerUserError("生成服务没有返回 message。")

    content = message.get("content")
    if isinstance(content, str):
        return content

    if isinstance(content, list):
        parts: List[str] = []
        for item in content:
            if isinstance(item, dict) and isinstance(item.get("text"), str):
                parts.append(item["text"])
        return "\n".join(parts)

    raise WorkerUserError("生成服务返回的标题格式异常。")


def clean_title(raw_title: str) -> str:
    title = raw_title.strip()
    title = re.sub(r"^[\s\d一二三四五六七八九十]+[、.．)）:-]+", "", title).strip()
    title = title.strip("\"'“”‘’`")
    return re.sub(r"\s+", "", title)


def sanitize_title(raw_title: str) -> str:
    title = clean_title(raw_title)
    if not title:
        raise WorkerUserError("生成服务返回了空标题。")
    if title.upper() in INVALID_TITLE_MARKERS or title.upper().startswith("INVALID_"):
        raise WorkerUserError(f"生成服务返回错误标记：{title}")
    return title


def forbidden_word_hits(title: str, settings: GenerationSettings, allowed_text: str = "") -> List[str]:
    return [
        word
        for word in settings.forbidden_words
        if word and title.count(word) > allowed_text.count(word)
    ]


def missing_old_title_characters(title: str, old_title: str) -> List[str]:
    title_counts = Counter(title)
    old_counts = Counter(old_title)
    missing: List[str] = []
    for character, required_count in old_counts.items():
        missing_count = required_count - title_counts.get(character, 0)
        if missing_count > 0:
            missing.append(character if missing_count == 1 else f"{character}×{missing_count}")
    return missing


def validate_title(
    raw_title: str,
    settings: GenerationSettings = GenerationSettings(),
    locked_old_title: str = "",
) -> str:
    title = sanitize_title(raw_title)
    locked_prefix = clean_title(locked_old_title)
    if locked_prefix:
        if len(locked_prefix) > 30:
            raise TitleValidationError(
                f"旧标题超过30个字，当前{len(locked_prefix)}个字；规则要求旧标题不可删改，无法生成合规标题。"
            )
        missing = missing_old_title_characters(title, locked_prefix)
        if missing:
            preview = "、".join(missing[:8])
            if len(missing) > 8:
                preview += "..."
            raise TitleValidationError(f"标题删减了宝贝旧标题内容，缺少：{preview}。")

    hits = forbidden_word_hits(title, settings, allowed_text=locked_prefix)
    if hits:
        raise TitleValidationError("标题命中禁用词：" + "、".join(hits))

    title_length = len(title)

    if title_length < 30:
        raise TitleValidationError(f"标题不足30个字，当前{title_length}个字。")
    if title_length > 30:
        raise TitleValidationError(f"标题超过30个字，当前{title_length}个字。")

    return title


def call_model(api_key: str, messages: List[Dict[str, object]]) -> str:
    payload = {
        "model": MODEL,
        "messages": messages,
        "temperature": 0.2,
        "stream": False,
    }
    request = urllib.request.Request(
        CHAT_COMPLETIONS_ENDPOINT,
        data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
        headers={
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
        },
        method="POST",
    )

    try:
        with urllib.request.urlopen(request, timeout=REQUEST_TIMEOUT_SECONDS) as response:
            response_payload = json.loads(response.read().decode("utf-8"))
    except urllib.error.HTTPError as error:
        body = error.read().decode("utf-8", errors="replace")
        message = body[:500] if body else error.reason
        raise WorkerUserError(f"生成服务请求失败：HTTP {error.code} {message}") from error
    except urllib.error.URLError as error:
        raise WorkerUserError(f"无法连接生成服务：{error.reason}") from error
    except (TimeoutError, socket.timeout) as error:
        raise WorkerUserError(
            f"生成服务响应超时（已等待 {REQUEST_TIMEOUT_SECONDS} 秒），请稍后重试或检查当前模型状态。"
        ) from error
    except json.JSONDecodeError as error:
        raise WorkerUserError("生成服务返回了无法解析的 JSON。") from error

    return sanitize_title(response_content(response_payload))


def mime_for_path(path: str) -> str:
    guessed, _ = mimetypes.guess_type(path)
    if guessed:
        return guessed
    if path.lower().endswith(".webp"):
        return "image/webp"
    return "application/octet-stream"


def generate_valid_title(
    api_key: str,
    row: ProductRow,
    image_data: Optional[bytes],
    image_mime: str,
    title_client: Callable[[str, List[Dict[str, object]]], str],
    settings: GenerationSettings = GenerationSettings(),
) -> str:
    locked_old_title = clean_title(row.old_title)
    if locked_old_title:
        if len(locked_old_title) > 30:
            raise TitleValidationError(
                f"旧标题超过30个字，当前{len(locked_old_title)}个字；规则要求旧标题不可删改，无法生成合规标题。"
            )
        if len(locked_old_title) == 30:
            return validate_title(locked_old_title, settings, locked_old_title=locked_old_title)

    raw_title = title_client(api_key, build_messages(row, image_data, image_mime, settings))
    candidate_title = clean_title(raw_title)

    try:
        return validate_title(raw_title, settings, locked_old_title=locked_old_title)
    except TitleValidationError as error:
        last_error = error

    if settings.max_retries == 0:
        raise TitleValidationError(f"{last_error}；已修正0次仍失败。") from last_error

    for attempt in range(1, settings.max_retries + 1):
        repaired_title = title_client(
            api_key,
            build_revision_messages(
                row,
                candidate_title,
                str(last_error),
                settings,
                attempt_number=attempt,
                max_retries=settings.max_retries,
            ),
        )
        candidate_title = clean_title(repaired_title)
        try:
            return validate_title(repaired_title, settings, locked_old_title=locked_old_title)
        except TitleValidationError as retry_error:
            last_error = retry_error

    raise TitleValidationError(f"{last_error}；已修正{settings.max_retries}次仍失败。") from last_error


def emit_progress_event(
    progress_callback: Optional[Callable[[Dict[str, object]], None]],
    event: Dict[str, object],
) -> None:
    if progress_callback is not None:
        progress_callback(event)


def generate_title_for_item(
    item: RowWorkItem,
    api_key: str,
    title_client: Callable[[str, List[Dict[str, object]]], str],
    settings: GenerationSettings,
    progress_callback: Optional[Callable[[Dict[str, object]], None]] = None,
) -> RowGenerationResult:
    started_at = time.monotonic()
    errors = list(item.preflight_errors)
    emit_progress_event(
        progress_callback,
        {
            "event": "row_started",
            "row_number": item.row.row_number,
            "status": "running",
            "title_length": None,
            "elapsed_seconds": 0,
            "message": f"第 {item.row.row_number} 行开始生成",
        },
    )

    try:
        title = generate_valid_title(
            api_key,
            item.row,
            item.image_data,
            item.image_mime,
            title_client,
            settings,
        )
        elapsed = time.monotonic() - started_at
        emit_progress_event(
            progress_callback,
            {
                "event": "row_finished",
                "row_number": item.row.row_number,
                "status": "processed",
                "title_length": len(title),
                "elapsed_seconds": round(elapsed, 2),
                "message": f"第 {item.row.row_number} 行已写入",
            },
        )
        return RowGenerationResult(item.row.row_number, title, "processed", tuple(errors), elapsed)
    except WorkerUserError as error:
        if item.image_data is not None:
            errors.append(f"第 {item.row.row_number} 行图片请求失败，已改用文本重试：{error}")
            try:
                title = generate_valid_title(
                    api_key,
                    item.row,
                    None,
                    "application/octet-stream",
                    title_client,
                    settings,
                )
                elapsed = time.monotonic() - started_at
                emit_progress_event(
                    progress_callback,
                    {
                        "event": "row_finished",
                        "row_number": item.row.row_number,
                        "status": "processed",
                        "title_length": len(title),
                        "elapsed_seconds": round(elapsed, 2),
                        "message": f"第 {item.row.row_number} 行已用文本重试写入",
                        "error_summary": errors[-1],
                    },
                )
                return RowGenerationResult(item.row.row_number, title, "processed", tuple(errors), elapsed)
            except WorkerUserError as retry_error:
                errors.append(f"第 {item.row.row_number} 行失败：{retry_error}")
                elapsed = time.monotonic() - started_at
                emit_progress_event(
                    progress_callback,
                    {
                        "event": "row_finished",
                        "row_number": item.row.row_number,
                        "status": "failed",
                        "title_length": None,
                        "elapsed_seconds": round(elapsed, 2),
                        "message": f"第 {item.row.row_number} 行失败",
                        "error_summary": errors[-1],
                    },
                )
                return RowGenerationResult(item.row.row_number, None, "failed", tuple(errors), elapsed)

        errors.append(f"第 {item.row.row_number} 行失败：{error}")
        elapsed = time.monotonic() - started_at
        emit_progress_event(
            progress_callback,
            {
                "event": "row_finished",
                "row_number": item.row.row_number,
                "status": "failed",
                "title_length": None,
                "elapsed_seconds": round(elapsed, 2),
                "message": f"第 {item.row.row_number} 行失败",
                "error_summary": errors[-1],
            },
        )
        return RowGenerationResult(item.row.row_number, None, "failed", tuple(errors), elapsed)


def generate_titles_concurrently(
    work_items: List[RowWorkItem],
    api_key: str,
    title_client: Callable[[str, List[Dict[str, object]]], str],
    max_workers: int = MAX_WORKERS,
    settings: GenerationSettings = GenerationSettings(),
    progress_callback: Optional[Callable[[Dict[str, object]], None]] = None,
) -> List[RowGenerationResult]:
    if not work_items:
        return []

    max_workers = min(max_workers, len(work_items))
    results: List[RowGenerationResult] = []

    with concurrent.futures.ThreadPoolExecutor(max_workers=max_workers) as executor:
        futures = [
            executor.submit(generate_title_for_item, item, api_key, title_client, settings, progress_callback)
            for item in work_items
        ]
        for future in concurrent.futures.as_completed(futures):
            results.append(future.result())

    return sorted(results, key=lambda result: result.row_number)


def generated_output_path(input_path: Path, now: Optional[dt.datetime] = None) -> Path:
    timestamp = (now or dt.datetime.now()).strftime("%Y%m%d-%H%M%S")
    candidate = input_path.with_name(f"{input_path.stem}_已生成标题_{timestamp}{input_path.suffix}")
    if not candidate.exists():
        return candidate

    counter = 2
    while True:
        suffixed = input_path.with_name(
            f"{input_path.stem}_已生成标题_{timestamp}_{counter}{input_path.suffix}"
        )
        if not suffixed.exists():
            return suffixed
        counter += 1


def copy_archive_with_modified_sheet(
    input_path: Path,
    output_path: Path,
    sheet_path: str,
    modified_sheet_xml: bytes,
) -> None:
    with zipfile.ZipFile(input_path, "r") as source, zipfile.ZipFile(output_path, "w") as target:
        for item in source.infolist():
            data = modified_sheet_xml if item.filename == sheet_path else source.read(item.filename)
            new_item = zipfile.ZipInfo(item.filename, date_time=item.date_time)
            new_item.compress_type = item.compress_type
            new_item.comment = item.comment
            new_item.extra = item.extra
            new_item.internal_attr = item.internal_attr
            new_item.external_attr = item.external_attr
            new_item.create_system = item.create_system
            target.writestr(new_item, data)


def process_workbook(
    input_path: Path,
    overwrite_existing: bool,
    api_key: str,
    title_client: Callable[[str, List[Dict[str, object]]], str] = call_model,
    now: Optional[dt.datetime] = None,
    max_workers: int = MAX_WORKERS,
    settings: GenerationSettings = GenerationSettings(),
    progress_callback: Optional[Callable[[Dict[str, object]], None]] = None,
) -> ProcessingResult:
    started_at = time.monotonic()

    if input_path.suffix.lower() != ".xlsx":
        raise WorkerUserError("只支持 .xlsx 文件。")
    if not input_path.is_file():
        raise WorkerUserError("找不到要处理的 .xlsx 文件。")

    sheet_path = ""
    sheet_root: ET.Element
    rows: List[ProductRow]
    shared_strings: List[str]
    work_items: List[RowWorkItem] = []
    skipped = 0

    with zipfile.ZipFile(input_path, "r") as archive:
        shared_strings = load_shared_strings(archive)
        sheet_path = first_worksheet_path(archive)
        sheet_root = ET.fromstring(archive.read(sheet_path))
        image_paths = load_cell_image_paths(archive)
        rows = extract_product_rows(sheet_root, shared_strings, image_paths)

        ensure_output_header(sheet_root, shared_strings)

        for row in rows:
            if row.existing_title and not overwrite_existing:
                skipped += 1
                emit_progress_event(
                    progress_callback,
                    {
                        "event": "row_started",
                        "row_number": row.row_number,
                        "status": "running",
                        "title_length": None,
                        "elapsed_seconds": 0,
                        "message": f"第 {row.row_number} 行检查已有标题",
                    },
                )
                emit_progress_event(
                    progress_callback,
                    {
                        "event": "row_finished",
                        "row_number": row.row_number,
                        "status": "skipped",
                        "title_length": len(row.existing_title),
                        "elapsed_seconds": 0,
                        "message": f"第 {row.row_number} 行已有标题，已跳过",
                    },
                )
                continue

            image_data: Optional[bytes] = None
            image_mime = "application/octet-stream"
            preflight_errors: List[str] = []
            if row.image_path:
                try:
                    image_data = archive.read(row.image_path)
                    image_mime = mime_for_path(row.image_path)
                except KeyError:
                    preflight_errors.append(f"第 {row.row_number} 行图片缺失，已用文本继续生成。")

            work_items.append(
                RowWorkItem(
                    row=row,
                    image_data=image_data,
                    image_mime=image_mime,
                    preflight_errors=tuple(preflight_errors),
                )
            )

    results = generate_titles_concurrently(
        work_items,
        api_key,
        title_client,
        max_workers=max_workers,
        settings=settings,
        progress_callback=progress_callback,
    )
    processed = 0
    failed = 0
    errors: List[str] = []
    for result in results:
        errors.extend(result.errors)
        if result.title is None:
            failed += 1
            continue
        write_title_to_row(sheet_root, result.row_number, result.title, shared_strings)
        processed += 1

    if not rows:
        raise WorkerUserError("没有找到可生成标题的数据行。")

    max_row = max((row.row_number for row in rows), default=1)
    update_dimension(sheet_root, max_row)
    modified_sheet_xml = serialize_xml(sheet_root)

    output_path = generated_output_path(input_path, now=now)
    copy_archive_with_modified_sheet(input_path, output_path, sheet_path, modified_sheet_xml)
    return ProcessingResult(
        output_path=output_path,
        total=len(rows),
        processed=processed,
        skipped=skipped,
        failed=failed,
        errors=errors,
        elapsed_seconds=time.monotonic() - started_at,
    )


def require_api_key(environment: Dict[str, str]) -> str:
    api_key = environment.get(API_KEY_ENV, "").strip()
    if not api_key:
        raise WorkerUserError(
            "缺少环境变量 GRSAI_API_KEY。如 key 已暴露，请先在后台轮换新 key，"
            "再通过环境变量提供后重试。"
        )
    return api_key


def parse_args(argv: Iterable[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Generate Tmall titles into an xlsx workbook.")
    parser.add_argument("input_xlsx", help="Path to the source .xlsx file.")
    parser.add_argument("--overwrite", action="store_true", help="Overwrite existing values in column F.")
    parser.add_argument("--max-workers", type=int, choices=[1, 3, 5], default=MAX_WORKERS, help="Concurrent row generation workers.")
    parser.add_argument("--settings-json", help="Path to a JSON settings file with extra_rules and forbidden_words.")
    parser.add_argument("--max-retries", type=int, choices=[0, 1, 2, 3], help="Maximum text-only title revision retries per row.")
    return parser.parse_args(list(argv))


def json_line_printer() -> Callable[[Dict[str, object]], None]:
    lock = threading.Lock()

    def print_event(event: Dict[str, object]) -> None:
        with lock:
            print(json.dumps(event, ensure_ascii=False), flush=True)

    return print_event


def main(argv: Iterable[str]) -> int:
    args = parse_args(argv)
    try:
        api_key = require_api_key(dict(os.environ))
        settings = GenerationSettings.from_json_file(Path(args.settings_json) if args.settings_json else None)
        if args.max_retries is not None:
            settings = dataclasses.replace(settings, max_retries=args.max_retries)
        result = process_workbook(
            Path(args.input_xlsx),
            args.overwrite,
            api_key,
            max_workers=args.max_workers,
            settings=settings,
            progress_callback=json_line_printer(),
        )
    except WorkerUserError as error:
        print(json.dumps({"ok": False, "error": str(error)}, ensure_ascii=False), file=sys.stderr)
        return 2
    except zipfile.BadZipFile:
        print(json.dumps({"ok": False, "error": "文件不是有效的 .xlsx 压缩包。"}, ensure_ascii=False), file=sys.stderr)
        return 2
    except Exception as error:
        print(json.dumps({"ok": False, "error": f"处理失败：{error}"}, ensure_ascii=False), file=sys.stderr)
        return 1

    print(json.dumps(result.as_json(), ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
