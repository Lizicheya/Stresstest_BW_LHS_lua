#!/usr/bin/env python
# -*- coding: utf-8 -*-
"""
合并 sprotorpc 目录下的所有协议文件到 sproto 格式
- 将所有 c2s（客户端到服务端）协议合并到 c2s.sproto
- 将所有 s2c（服务端到客户端）协议合并到 s2c.sproto
- 类型定义（如 .ComBuild）在两个文件中都包含

用法:
    python merge_protos_to_sproto.py                     # 使用脚本所在目录的 sproto/ 作为输入,脚本目录作为输出
    python merge_protos_to_sproto.py --input DIR --output DIR
"""
import os
import re
import sys


# 基于脚本自身位置解析默认路径,避免硬编码绝对路径(尤其开头的空格/不可见字符)
BASE_DIR = os.path.dirname(os.path.abspath(__file__))
DEFAULT_INPUT = os.path.join(BASE_DIR, 'sproto')
DEFAULT_OUTPUT = BASE_DIR

PACKAGE_DEF = (
    ".package {\n"
    "    type 0 : integer            # 协议类型\n"
    "    session 1: integer          # client server 各维护一套自增的id\n"
    "    ud 2 : integer              # response:用于错误码;推送:用户包确认\n"
    "}\n\n"
)


def _extract_blocks(content, marker_regex):
    """
    提取所有形如 <marker> [[ .... ]] 的长字符串块内容。

    关键点:要求 marker 所在行"恰好以 [[ 结尾"(可跟空白/注释),即真正的 Lua 长字符串起始。
    这样可排除生成器(如 genClientQueryRspSproto.lua)里嵌在双引号中的
        str = str .. "xxx.c2s = xxx.struct..[[\\n"
    这类字面量——它们的 [[ 后面还有转义文本,行尾不是 [[。

    :param content: 文件内容
    :param marker_regex: 匹配 marker 行的正则(需为单行、行尾锚定 $)
    :return: 块内容列表(已 strip)
    """
    blocks = []
    line_re = re.compile(marker_regex, re.M)
    for m in line_re.finditer(content):
        # 从 marker 行末([[ 之后)开始,找最近的 ]] 作为块结束
        start = m.end()
        end = content.find(']]', start)
        if end < 0:
            continue
        block = content[start:end].strip()
        if block and block not in blocks:
            blocks.append(block)
    return blocks


# marker 行允许前导空白、可选 local/变量名前缀;行尾必须是 [[,不允许引号等其它字符
_STRUCT_MARKER = r'^[ \t]*(?:local[ \t]+)?(?:[A-Za-z_]\w*\.)?struct\s*=\s*\[\[[ \t]*$'
_COMMON_MARKER = r'^[ \t]*local\s+common\s*=\s*\[\[[ \t]*$'
_PROTO_MARKER = r'^[ \t]*local\s+proto\s*=\s*\[\[[ \t]*$'


def extract_struct(content):
    """
    从协议文件中提取所有 struct 定义块
    :param content: 文件内容
    :return: struct 内容列表
    """
    structs = []
    for marker in (_STRUCT_MARKER, _COMMON_MARKER, _PROTO_MARKER):
        for block in _extract_blocks(content, marker):
            if block not in structs:
                structs.append(block)
    return structs


def extract_proto_section(content, section_name):
    """
    从协议文件中提取指定的部分（c2s 或 s2c）
    支持两种格式：
    1. section_name = variable.struct .. [[...]]
    2. section_name = [[...]]
    :param content: 文件内容
    :param section_name: 'c2s' 或 's2c'
    :return: 提取的协议内容（不包含 struct 部分）
    """
    # marker 行: xxx.c2s = xxx.struct..[[  或  xxx.c2s = [[  (行尾必须是 [[)
    marker = (
        rf'^[ \t]*(?:[A-Za-z_]\w*\.)?{section_name}\s*=\s*'
        rf'(?:[A-Za-z_]\w*\.struct\s*\.\.\s*)?\[\[[ \t]*$'
    )
    blocks = _extract_blocks(content, marker)
    return blocks[0] if blocks else ""


def find_proto_files(base_path):
    """
    查找所有协议文件（排除 luadoc 目录和 .meta 文件）
    :param base_path: 基础路径
    :return: 文件路径列表
    """
    proto_files = []

    for root, dirs, files in os.walk(base_path):
        # 排除 luadoc 目录
        dirs[:] = [d for d in dirs if d != 'luadoc']

        for file in files:
            if file.endswith('.lua') and not file.endswith('.meta') and file != 'readme.lua':
                full_path = os.path.join(root, file)
                proto_files.append(full_path)

    proto_files.sort()
    return proto_files


def merge_protos(input_dir, output_dir):
    """
    合并所有协议文件
    :param input_dir: 输入目录
    :param output_dir: 输出目录
    """
    input_dir = os.path.abspath(input_dir)
    output_dir = os.path.abspath(output_dir)
    print(f"开始合并协议文件，输入目录: {input_dir}")
    print(f"输出目录: {output_dir}")

    # 查找所有协议文件
    proto_files = find_proto_files(input_dir)
    print(f"找到 {len(proto_files)} 个协议文件")
    # 防御:输入目录错误/为空时,不再静默产出空壳文件
    if not proto_files:
        raise RuntimeError(
            f"输入目录下未找到任何 .lua 协议文件: {input_dir}\n"
            f"请检查 --input 路径是否正确(注意开头/结尾的空格或不可见字符)。"
        )

    # 收集所有 struct、c2s、s2c
    all_structs = set()
    all_c2s = []
    all_s2c = []
    skipped = []

    for file_path in proto_files:
        try:
            with open(file_path, 'r', encoding='utf-8') as f:
                content = f.read()

            file_name = os.path.basename(file_path)

            # 提取 struct 定义
            structs = extract_struct(content)
            for s in structs:
                all_structs.add(s)

            # 提取 c2s 部分
            c2s_content = extract_proto_section(content, 'c2s')
            if c2s_content:
                all_c2s.append((file_name, c2s_content))

            # 提取 s2c 部分
            s2c_content = extract_proto_section(content, 's2c')
            if s2c_content:
                all_s2c.append((file_name, s2c_content))

        except Exception as e:
            print(f"处理文件 {file_path} 时出错: {e}")

    # 防御:提取结果为空时明确报错,避免再次产出空壳
    if not all_structs and not all_c2s and not all_s2c:
        raise RuntimeError(
            "协议文件已找到,但未提取到任何 struct/c2s/s2c 内容。\n"
            "请检查协议文件的定义格式是否为 xxx.struct/c2s/s2c = [[...]]。"
        )
    if not all_c2s or not all_s2c:
        print(f"警告: c2s={len(all_c2s)} 个, s2c={len(all_s2c)} 个, 有一侧为空,请检查协议格式!")

    # 确保输出目录存在
    os.makedirs(output_dir, exist_ok=True)

    # struct 排序,保证每次产出稳定可复现(set 遍历顺序不稳定)
    sorted_structs = sorted(all_structs)

    def write_output(path, sections, label):
        with open(path, 'w', encoding='utf-8') as f:
            f.write(PACKAGE_DEF)
            for struct_def in sorted_structs:
                f.write(struct_def)
                f.write("\n\n")
            f.write("\n")
            for file_name, body in sections:
                f.write(f"# === {file_name} ===\n{body}\n\n")
        size = os.path.getsize(path)
        print(f"{label} 已生成: {len(sorted_structs)} 个 struct 定义, {len(sections)} 个协议, {size} 字节")

    c2s_output = os.path.join(output_dir, 'c2s.sproto')
    s2c_output = os.path.join(output_dir, 's2c.sproto')
    write_output(c2s_output, all_c2s, 'c2s.sproto')
    write_output(s2c_output, all_s2c, 's2c.sproto')

    print("\n合并完成！")
    print(f"c2s.sproto 路径: {c2s_output}")
    print(f"s2c.sproto 路径: {s2c_output}")


def parse_args(argv):
    input_dir = DEFAULT_INPUT
    output_dir = DEFAULT_OUTPUT
    i = 0
    while i < len(argv):
        arg = argv[i]
        if arg in ('--input', '-i') and i + 1 < len(argv):
            input_dir = argv[i + 1].strip()
            i += 2
        elif arg in ('--output', '-o') and i + 1 < len(argv):
            output_dir = argv[i + 1].strip()
            i += 2
        else:
            i += 1
    return input_dir, output_dir


if __name__ == '__main__':
    in_dir, out_dir = parse_args(sys.argv[1:])
    merge_protos(in_dir, out_dir)
