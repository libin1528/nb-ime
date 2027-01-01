#!/usr/bin/env python3
"""生成 NB 输入法精简版 Rime 词库与方案配置（基于雾凇拼音 rime-ice 8105 + 高频 base 词库）。"""
import os
import sys

ROOT = os.path.dirname(os.path.abspath(__file__))
SRC_DIR = sys.argv[1] if len(sys.argv) > 1 else "/tmp/rime-ice-src"
OUT_DIR = os.path.join(ROOT, "Shared")
os.makedirs(OUT_DIR, exist_ok=True)

MAX_BASE_ENTRIES = 100_000


def parse_dict_entries(path: str):
    entries = []
    in_body = False
    with open(path, "r", encoding="utf-8") as f:
        for line in f:
            s = line.rstrip("\r\n")
            if not in_body:
                if s == "...":
                    in_body = True
                continue
            if not s or s.startswith("#"):
                continue
            parts = s.split("\t")
            if len(parts) < 2:
                continue
            word = parts[0].strip()
            code = parts[1].strip()
            weight = 0
            if len(parts) >= 3:
                try:
                    weight = int(parts[2].strip())
                except ValueError:
                    weight = 0
            if word and code:
                entries.append((word, code, weight))
    return entries


chars_path = os.path.join(SRC_DIR, "8105.dict.yaml")
base_path = os.path.join(SRC_DIR, "base.dict.yaml")

char_entries = parse_dict_entries(chars_path)
base_entries = parse_dict_entries(base_path)

# 按权重降序筛选高频词（保留常用单字与前 MAX_BASE_ENTRIES 条高频词）
base_entries.sort(key=lambda x: x[2], reverse=True)
selected_base = base_entries[:MAX_BASE_ENTRIES]

# 两种布局共用这张表。显式导入主表和手工维护的移动端补充表，重建时只覆盖主表。
dict_out = os.path.join(OUT_DIR, "nb_pinyin.dict.yaml")
with open(dict_out, "w", encoding="utf-8") as f:
    f.write(
        """# Rime dictionary
# encoding: utf-8
# Derived from iDvel/rime-ice (GPL-3.0) trimmed for mobile keyboard extension memory budget.
---
name: nb_pinyin
version: "1.1"
sort: by_weight
use_preset_vocabulary: false
import_tables:
  - nb_pinyin
  - nb_mobile
...
"""
    )
    seen = set()
    for word, code, weight in char_entries:
        key = (word, code)
        if key in seen:
            continue
        seen.add(key)
        f.write(f"{word}\t{code}\t{max(weight, 1)}\n")
    for word, code, weight in selected_base:
        key = (word, code)
        if key in seen:
            continue
        seen.add(key)
        f.write(f"{word}\t{code}\t{max(weight, 1)}\n")

print(f"Wrote {len(seen)} entries to {dict_out}")

default_yaml = """# Rime default settings for NB IME
config_version: "1.0"
schema_list:
  - schema: nb_pinyin
  - schema: nb_t9

menu:
  page_size: 9

ascii_composer:
  good_old_caps_lock: true
  switch_key:
    Shift_L: noop
    Shift_R: noop
    Control_L: noop
    Control_R: noop
    Caps_Lock: noop
    Eisu_toggle: noop
"""

with open(os.path.join(OUT_DIR, "default.yaml"), "w", encoding="utf-8") as f:
    f.write(default_yaml)

nb_pinyin_schema = """# Rime schema: NB 26键全拼
schema:
  schema_id: nb_pinyin
  name: NB 26键拼音
  version: "1.0"

engine:
  processors:
    - speller
    - selector
    - navigator
    - express_editor
  segmentors:
    - abc_segmentor
    - fallback_segmentor
  translators:
    - script_translator
  filters:
    - uniquifier

speller:
  alphabet: zyxwvutsrqponmlkjihgfedcba
  delimiter: " '"
  algebra:
    - erase/^xx$/
    - abbrev/^([a-z]).+$/$1/
    - abbrev/^([zcs]h).+$/$1/
    - derive/^([nl])ve$/$1ue/
    - derive/^([jqxy])u/$1v/
    - derive/un$/uen/
    - derive/ui$/uei/
    - derive/iu$/iou/
    - derive/([aeiou])ng$/$1gn/
    - derive/([dtngkhrzcs])o(u|ng)$/$1o/
    - derive/ong$/on/
    - derive/ao$/oa/
    - derive/([iu])a(o|ng?)$/a$1$2/

translator:
  dictionary: nb_pinyin
  prism: nb_pinyin
  enable_user_dict: true
  enable_sentence: true
  max_homophones: 3
  max_sentences: 3
  # 收窄低置信度的组句备选，给整词和分段选字留出位置。
  sentence_cutoff_threshold: 0.01
  enable_completion: true
  initial_quality: 1.0
"""

with open(os.path.join(OUT_DIR, "nb_pinyin.schema.yaml"), "w", encoding="utf-8") as f:
    f.write(nb_pinyin_schema)

nb_t9_schema = """# Rime schema: NB 中文九宫格 (T9)
schema:
  schema_id: nb_t9
  name: NB 九宫格拼音
  version: "1.1"
  dependencies:
    - nb_t9_abbrev

engine:
  processors:
    - speller
    - selector
    - navigator
    - express_editor
  segmentors:
    - abc_segmentor
    - fallback_segmentor
  translators:
    - script_translator
    - script_translator@short
  filters:
    - uniquifier

speller:
  alphabet: "23456789'"
  delimiter: " '"
  algebra:
    - erase/^xx$/
    - xlit/abcdefghijklmnopqrstuvwxyz/22233344455566677778889999/

translator:
  dictionary: nb_pinyin
  prism: nb_t9
  enable_user_dict: true
  enable_sentence: true
  max_homophones: 3
  max_sentences: 3
  # 收窄低置信度的组句备选，给整词和分段选字留出位置。
  sentence_cutoff_threshold: 0.01
  enable_completion: true
  spelling_hints: 16
  initial_quality: 1.0

# 不把简拼引入主索引，避免整音和高频单字被缩写抢位。保留读音供侧栏选音。
short:
  dictionary: nb_pinyin
  prism: nb_t9_abbrev
  enable_user_dict: false
  enable_sentence: false
  enable_completion: false
  spelling_hints: 16
  initial_quality: -25.0
"""

nb_t9_abbrev_schema = """# 仅供 nb_t9 构建简拼索引，不作为独立键盘提供。
schema:
  schema_id: nb_t9_abbrev
  name: NB 九宫格简拼索引
  version: "1.1"

speller:
  alphabet: "23456789'"
  delimiter: " '"
  algebra:
    - erase/^xx$/
    - xlit/abcdefghijklmnopqrstuvwxyz/22233344455566677778889999/
    # 单键成音的 2、3、6 也能作声母。例如 456 包含 h-k-n，可选「很可能」。
    # 仅副索引允许简拼，保留 a/e/o 单音供锁音后续打（如 25 选 a li）。
    - abbrev/^([2-9]).+$/$1/

translator:
  dictionary: nb_pinyin
  prism: nb_t9_abbrev
"""

with open(os.path.join(OUT_DIR, "nb_t9.schema.yaml"), "w", encoding="utf-8") as f:
    f.write(nb_t9_schema)

with open(os.path.join(OUT_DIR, "nb_t9_abbrev.schema.yaml"), "w", encoding="utf-8") as f:
    f.write(nb_t9_abbrev_schema)

print("Generated default.yaml, nb_pinyin.schema.yaml, nb_t9.schema.yaml, nb_t9_abbrev.schema.yaml")
