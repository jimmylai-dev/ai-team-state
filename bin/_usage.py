# bin/_usage.py — bin/usage 的計算，由 bin/usage 以 python3 -I 執行，不直接用。
#
#   python3 -I bin/_usage.py <EVENTS.log> <任務書> <proj> <slug> <TEAM_STATE> [--write]
#
# 環境變數：HOME、CODEX_HOME（預設 $HOME/.codex）、CLAUDE_CONFIG_DIR（另外加查的 claude 設定目錄）。
#
# 開發 agent（<proj>-rd）：在三種引擎的 session 檔裡找派工 prompt（bin/spawn-agent 寫的「讀完後接著讀任務書 <任務書>」）
# 指到本任務的 session，把裡面每一次回覆的用量加起來：
#   - codex：${CODEX_HOME:-~/.codex}/sessions/<年>/<月>/<日>/rollout-*.jsonl（.jsonl.zst 有 zstd 才讀），token_count 是累計值，換成每段的差。
#   - claude：~/.claude*/projects/<專案 cwd 把英數以外換成 -> 底下的 *.jsonl（含 subagents），assistant 回覆的 usage 依 message.id 去重。
#   - agy：~/.gemini/antigravity-cli/brain/<id>/.system_generated/logs/transcript_full.jsonl 的 PLANNER_RESPONSE。
# 同一個 session 之後若送進另一份已存在的任務書（tasks/<proj>-<別的 slug>.md），從那則訊息起不算本任務。
# 用量依 <proj>-rd 每次 DONE 的時間切成各輪（DONE 後 120 秒內的收尾回覆算進該輪，最後一次 DONE 之後的也算最後一輪）。
# 唯讀角色（review-rd、logic-rd）：加總 EVENTS.log 裡 DONE 事件的 tok=。verify 不用模型，不列。lead 不計入。
#
# 四欄一律是 輸入（不含快取）／快取讀取／快取寫入／輸出（含推理、思考）；引擎沒給的欄位是 -。
#
# 「API 參考金額」：照下方 PRICES 的官方 API 標準定價換算成美元，只當比較用的參考，不是實際帳單（用的是訂閱）。
# 開發 agent 每一次回覆照自己的模型計價；review、logic 照事件的 model=。沒有單價的模型不計，表下註明。
# 單次請求超過長上下文門檻（例如 OpenAI 的 272K）的加價沒有算。

import glob
import json
import os
import re
import subprocess
import sys
import time

GRACE = 120  # DONE 之後還算同一輪的秒數
SPAWN = "接著讀任務書 "

# 每百萬 token 的美元單價：(輸入, 快取讀取, 快取寫入, 輸出)，快取寫入 None = 引擎不回報寫入。調價時改這裡與 PRICE_NOTE。
PRICE_NOTE = "2026-12-15 查的官方 API 標準定價"
PRICES = {
    # Anthropic（claude-api skill 內附價格表，2026-11-03）。快取寫入照 1 小時快取（輸入的 2 倍）；
    # session 檔有分 5 分鐘快取時，那部分照輸入的 1.25 倍（CLAUDE_5M）。
    "claude-opus-5-5": (4.00, 0.20, 8.00, 20.00),
    "claude-sonnet-5-5": (2.00, 0.10, 4.00, 10.00),
    # OpenAI（developers.openai.com/api/docs/pricing，輸入 272K 以內）。快取寫入取 30 分鐘那一檔。
    "gpt-6.3-astra": (8.00, 0.40, 10.00, 40.00),
    "gpt-6.2-sol": (2.00, 0.10, 2.50, 10.00),
    # Google（aistudio.google.com/docs/pricing）。輸出價已含 thinking。
    "gemini-4-carbon": (4.00, 0.20, None, 20.00),
    "gemini-4-neon": (3.00, 0.15, None, 15.00),
    "gemini-4-hydrogen": (1.50, 0.075, None, 7.50),
}
CLAUDE_5M = 1.25
ALIASES = {"opus": "claude-opus-5-5", "sonnet": "claude-sonnet-5-5"}   # claude CLI 別名（舊事件沒有實際名稱時）


def price_of(model):
    return PRICES.get(ALIASES.get(model or "", model or ""))


def cost_parts(rec, model, cw5m=0):
    """一筆用量的 API 參考金額（美元），拆成 [輸入, 快取讀取, 快取寫入, 輸出]；模型沒有單價就回 None"""
    p = price_of(model)
    if p is None:
        return None
    inp, cr, cw, out = (x or 0 for x in rec)
    w = 0
    if cw and p[2] is not None:
        five = min(cw5m or 0, cw)
        w = five * p[0] * CLAUDE_5M + (cw - five) * p[2]
    return [inp * p[0] / 1e6, cr * p[1] / 1e6, w / 1e6, out * p[3] / 1e6]


def cost(rec, model, cw5m=0):
    """一筆用量的 API 參考金額（美元）；模型沒有單價就回 None"""
    parts = cost_parts(rec, model, cw5m)
    return None if parts is None else sum(parts)


def die(msg):
    sys.stderr.write("錯誤：%s\n" % msg)
    sys.exit(1)


def iso_ts(s):
    """ISO 8601（UTC，結尾 Z 或 +00:00）→ epoch 秒；看不懂就回 None。"""
    if not isinstance(s, str):
        return None
    m = re.match(r"(\d{4})-(\d\d)-(\d\d)T(\d\d):(\d\d):(\d\d)(?:\.\d+)?(Z|[+-]\d\d:?\d\d)?$", s)
    if not m:
        return None
    y, mo, d, h, mi, se = (int(x) for x in m.groups()[:6])
    import calendar
    t = calendar.timegm((y, mo, d, h, mi, se, 0, 0, 0))
    tz = m.group(7)
    if tz and tz != "Z":
        sign = 1 if tz[0] == "+" else -1
        hh, mm = int(tz[1:3]), int(tz[-2:])
        t -= sign * (hh * 3600 + mm * 60)
    return t


def local_ts(date, clock):
    """EVENTS.log 的本機時間 → epoch 秒。"""
    try:
        return time.mktime(time.strptime(date + " " + clock, "%Y-%m-%d %H:%M:%S"))
    except ValueError:
        return None


def num(v):
    return v if isinstance(v, int) and not isinstance(v, bool) and v >= 0 else None


def text_of(content):
    if isinstance(content, str):
        return content
    if isinstance(content, list):
        return " ".join(str(c.get("text", "")) for c in content if isinstance(c, dict))
    return ""


# ---------- 任務與事件 ----------

def read_events(path, proj, slug):
    """回傳 (rd 的 DONE 時間, rd 的所有事件時間, review 的 tok 清單, logic 的 tok 清單)"""
    rd_done, rd_all, review, logic = [], [], [], []
    if not os.path.isfile(path):
        return rd_done, rd_all, review, logic
    with open(path, encoding="utf-8", errors="replace") as f:
        for line in f:
            p = line.rstrip("\n").split(" ")
            if len(p) < 6 or not re.match(r"^\d{4}-\d\d-\d\d$", p[0]):
                continue
            kind, role, eproj, eslug = p[2], p[3].split("@")[0], p[4], p[5]
            if eslug != slug:
                continue
            ts = local_ts(p[0], p[1])
            m = re.search(r" tok=(\S+)$", line.rstrip("\n"))
            tok = m.group(1) if m else None
            m = re.search(r" model=(\S+) tok=", line)
            tok = (tok, m.group(1) if m else None)
            if role == proj + "-rd" and eproj == proj:
                rd_all.append(ts)
                if kind == "DONE":
                    rd_done.append(ts)
            elif kind == "DONE" and role == "review-rd" and eproj == proj:
                review.append(tok)
            elif kind == "DONE" and role == "logic-rd" and eproj in (proj, "-"):
                logic.append(tok)
    return rd_done, [t for t in rd_all if t is not None], review, logic


def parse_tok(tok):
    """'1/2/-/4' → [1, 2, None, 4]；'total:N' → ('total', N)；其他 → None"""
    if not tok:
        return None
    m = re.match(r"^total:(\d+)$", tok)
    if m:
        return ("total", int(m.group(1)))
    parts = tok.split("/")
    if len(parts) != 4 or not all(re.match(r"^(\d+|-)$", x) for x in parts):
        return None
    return [None if x == "-" else int(x) for x in parts]


# ---------- 各引擎的 session ----------
# 每個 session 整理成 dict：engine、id、model、records=[(ts, [in, cr, cw, out])]、user=[(ts, 文字)]

def task_ref(text, state, proj):
    """訊息裡提到的任務書 slug（只認 <TEAM_STATE>/tasks[/done]/<proj>-<slug>.md）"""
    out = []
    for m in re.finditer(re.escape(state) + r"/tasks/(?:done/)?" + re.escape(proj) + r"-([A-Za-z0-9._-]+?)\.md", text):
        out.append(m.group(1))
    return out


def open_lines(path):
    if path.endswith(".zst"):
        try:
            r = subprocess.run(["zstd", "-dc", path], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True)
        except (OSError, subprocess.CalledProcessError):
            return None
        return r.stdout.decode("utf-8", "replace").splitlines()
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            return f.read().splitlines()
    except OSError:
        return None


def jsonl(lines):
    for line in lines:
        try:
            e = json.loads(line)
        except ValueError:
            continue
        if isinstance(e, dict):
            yield e


def quick_match(path, needle):
    """先用位元組比對篩掉不相干的檔案（.zst 不篩）"""
    if path.endswith(".zst"):
        return True
    try:
        with open(path, "rb") as f:
            return needle.encode("utf-8") in f.read()
    except OSError:
        return False


def codex_sessions(home, task, days, notes):
    root = os.path.join(os.environ.get("CODEX_HOME") or os.path.join(home, ".codex"), "sessions")
    files = []
    for d in days:
        files += glob.glob(os.path.join(root, d, "rollout-*.jsonl")) + glob.glob(os.path.join(root, d, "rollout-*.jsonl.zst"))
    if not days:
        files = glob.glob(os.path.join(root, "*", "*", "*", "rollout-*.jsonl*"))
    out, skipped = [], 0
    for f in sorted(set(files)):
        if not quick_match(f, task):
            continue
        lines = open_lines(f)
        if lines is None:
            skipped += 1
            continue
        s = {"engine": "codex", "id": "", "model": "", "records": [], "user": []}
        prev = [0, 0, 0, 0]
        for e in jsonl(lines):
            p = e.get("payload") if isinstance(e.get("payload"), dict) else {}
            ts = iso_ts(e.get("timestamp"))
            if e.get("type") == "session_meta":
                s["id"] = str(p.get("id") or "")
            elif e.get("type") == "turn_context" and p.get("model"):
                s["model"] = str(p["model"])
            elif e.get("type") == "response_item" and p.get("type") == "message" and p.get("role") == "user":
                s["user"].append((ts, text_of(p.get("content"))))
            elif p.get("type") == "token_count" and isinstance(p.get("info"), dict):
                u = p["info"].get("total_token_usage")
                if not isinstance(u, dict) or ts is None:
                    continue
                inp, cached = num(u.get("input_tokens")), num(u.get("cached_input_tokens"))
                cw, o = num(u.get("cache_write_input_tokens")), num(u.get("output_tokens"))
                if inp is None or cached is None or o is None:
                    continue
                cur = [inp - cached, cached, cw or 0, o]
                delta = [c - q for c, q in zip(cur, prev)]
                if any(x < 0 for x in delta):   # 累計值倒退（不該發生）：當成重新起算
                    delta = cur
                prev = cur
                s["records"].append((ts, delta[:2] + ([delta[2]] if cw is not None else [None]) + delta[3:], s["model"], 0))
        out.append(s)
    if skipped:
        notes.append("有 %d 個 codex rollout 是 .zst 壓縮檔，本機沒有 zstd 讀不了，用量可能少算" % skipped)
    return out


def claude_sessions(home, task, cwd, notes):
    if not cwd:
        notes.append("任務書沒有「專案 cwd」，claude 的 session 沒有查")
        return []
    enc = re.sub(r"[^A-Za-z0-9]", "-", cwd)
    dirs = set(glob.glob(os.path.join(home, ".claude", "projects", enc)) +
               glob.glob(os.path.join(home, ".claude-*", "projects", enc)))
    if os.environ.get("CLAUDE_CONFIG_DIR"):
        dirs |= set(glob.glob(os.path.join(os.environ["CLAUDE_CONFIG_DIR"], "projects", enc)))
    out = []
    for d in sorted(dirs):
        for f in sorted(glob.glob(os.path.join(d, "*.jsonl"))):
            if not quick_match(f, task):
                continue
            sid = os.path.basename(f)[:-6]
            files = [f] + sorted(glob.glob(os.path.join(d, sid, "subagents", "*.jsonl")))
            s = {"engine": "claude", "id": sid, "model": "", "records": [], "user": []}
            seen = {}
            for i, path in enumerate(files):
                lines = open_lines(path) or []
                for e in jsonl(lines):
                    ts = iso_ts(e.get("timestamp"))
                    m = e.get("message") if isinstance(e.get("message"), dict) else {}
                    if i == 0 and e.get("type") == "user" and not e.get("isMeta") and not e.get("isSidechain"):
                        t = text_of(m.get("content"))
                        if t:
                            s["user"].append((ts, t))
                    elif e.get("type") == "assistant" and isinstance(m.get("usage"), dict) and ts is not None:
                        u = m["usage"]
                        key = (path, m.get("id") or e.get("uuid"))
                        rec = [num(u.get("input_tokens")), num(u.get("cache_read_input_tokens")),
                               num(u.get("cache_creation_input_tokens")), num(u.get("output_tokens"))]
                        cc = u.get("cache_creation") if isinstance(u.get("cache_creation"), dict) else {}
                        cw5m = num(cc.get("ephemeral_5m_input_tokens")) or 0
                        model = str(m.get("model") or "")
                        if key in seen:   # 同一則回覆的多個內容區塊：留最後一筆（輸出數最完整）
                            seen[key] = (seen[key][0], rec, model, cw5m)
                        else:
                            seen[key] = (ts, rec, model, cw5m)
                        if i == 0 and m.get("model") and not str(m["model"]).startswith("<"):
                            s["model"] = str(m["model"])
            s["records"] = sorted(seen.values(), key=lambda r: r[0])
            out.append(s)
    return out


def agy_sessions(home, task):
    out = []
    for f in sorted(glob.glob(os.path.join(home, ".gemini", "antigravity-cli", "brain", "*",
                                           ".system_generated", "logs", "transcript_full.jsonl"))):
        if not quick_match(f, task):
            continue
        s = {"engine": "agy", "id": f.split(os.sep)[-4], "model": "", "records": [], "user": []}
        for e in jsonl(open_lines(f) or []):
            ts = iso_ts(e.get("created_at"))
            if e.get("type") == "USER_INPUT":
                s["user"].append((ts, str(e.get("content") or "")))
            elif e.get("type") == "PLANNER_RESPONSE" and ts is not None:
                model = re.sub(r"-(low|medium|high|xhigh|max)$", "", str(e.get("model") or ""))
                s["records"].append((ts, [num(e.get("input_tokens")), num(e.get("cache_read_tokens")), None,
                                          num(e.get("output_tokens"))], model, 0))
                if model:
                    s["model"] = model
        out.append(s)
    return out


def task_window(s, task, state, proj, slug):
    """派工 prompt 指到本任務 → (起點, 終點或 None, 被切斷的原因)；不是本任務的 session → None"""
    first = None
    for ts, t in s["user"]:
        if SPAWN in t:
            first = (ts, t)
            break
    if not first or (SPAWN + task) not in first[1]:
        return None
    start = first[0]
    for ts, t in s["user"]:
        if ts is None or start is None or ts <= start:
            continue
        others = [x for x in task_ref(t, state, proj) if x != slug and other_task(state, proj, x, slug)]
        if others:
            return (start, ts, others[0])
    return (start, None, None)


def other_task(state, proj, name, slug):
    """tasks[/done]/<proj>-<name>.md 是另一份任務書嗎：要有任務書的「| slug |」列，而且 slug 不是本任務。
    退回說明檔（例如 <proj>-<slug>-fix1.md）沒有這一列，不算換任務。"""
    for d in ("tasks", os.path.join("tasks", "done")):
        p = os.path.join(state, d, "%s-%s.md" % (proj, name))
        try:
            with open(p, encoding="utf-8", errors="replace") as f:
                for line in f:
                    m = re.match(r"^\| slug \| `([^`]*)`", line)
                    if m:
                        return m.group(1) != slug
        except OSError:
            continue
    return False


# ---------- 加總與輸出 ----------

def add(acc, rec):
    for i, v in enumerate(rec):
        if v is not None:
            acc[i] = (acc[i] or 0) + v
    return acc


def fmt(v):
    return "-" if v is None else "{:,}".format(v)


def main():
    a = sys.argv[1:]
    write = "--write" in a
    a = [x for x in a if x != "--write"]
    if len(a) != 5:
        die("用法：_usage.py <EVENTS.log> <任務書> <proj> <slug> <TEAM_STATE> [--write]")
    events, task, proj, slug, state = a
    home = os.environ.get("HOME") or os.path.expanduser("~")
    canon = os.path.join(state, "tasks", "%s-%s.md" % (proj, slug))   # 派工 prompt 寫的是 tasks/ 底下的路徑
    notes = []

    cwd = ""
    with open(task, encoding="utf-8", errors="replace") as f:
        for line in f:
            m = re.match(r"^\| 專案 cwd \| `([^`]*)`", line)
            if m:
                cwd = m.group(1)
                break

    rd_done, rd_all, review, logic = read_events(events, proj, slug)
    days = []
    if rd_all:   # codex 只查事件前後各一天的資料夾
        t0, t1 = min(rd_all) - 86400, max(rd_all) + 86400
        t = t0
        while t <= t1 + 86399:
            days.append(time.strftime("%Y/%m/%d", time.gmtime(t)))
            t += 86400
        days = sorted(set(days))

    sessions = codex_sessions(home, canon, days, notes) + claude_sessions(home, canon, cwd, notes) + agy_sessions(home, canon)
    bounds = [t + GRACE for t in rd_done]
    rows, any_total = [], 0
    unpriced = set()
    found = 0

    def bucket():   # 四欄 token＋金額＋有沒有沒單價的用量＋金額四欄組成
        return [None, None, None, None, None, False, [0.0] * 4]

    def charge(acc, rec, model, cw5m=0):
        add(acc, rec)
        parts = cost_parts(rec, model, cw5m)
        if parts is None:
            if any(rec):
                acc[5] = True
                unpriced.add(model or "（不明）")
        else:
            acc[4] = (acc[4] or 0) + sum(parts)
            acc[6] = [a + b for a, b in zip(acc[6], parts)]

    for s in sessions:
        w = task_window(s, canon, state, proj, slug)
        if not w:
            continue
        found += 1
        start, end, other = w
        if other:
            notes.append("%s session %s 之後被送進另一份任務書（%s-%s），從那則訊息起不算本任務" % (s["engine"], s["id"][:8], proj, other))
        nb = max(len(bounds), 1)
        per = [bucket() for _ in range(nb)]
        for ts, rec, model, cw5m in s["records"]:
            if (start is not None and ts < start - 5) or (end is not None and ts >= end):
                continue
            k = next((i for i, b in enumerate(bounds) if ts <= b), nb - 1)
            charge(per[k], rec, model or s["model"], cw5m)
        label = "%s／%s" % (s["engine"], s["model"] or "?")
        for k, acc in enumerate(per):
            if all(v is None for v in acc[:4]):
                continue
            rows.append(("%s-rd" % proj, "r%d" % (k + 1), label, acc, "%s session %s" % (s["engine"], s["id"][:8])))
    if not found:
        notes.append("找不到 %s-rd 的 session（派工 prompt 指到 %s 的）：session 檔可能已清掉，或不是用 bin/spawn-agent 派的" % (proj, canon))

    for role, toks in (("review-rd", review), ("logic-rd", logic)):
        for k, (tok, model) in enumerate(toks):
            v = parse_tok(tok)
            acc = bucket()
            label = model or "—"
            if v is None:
                rows.append((role, "r%d" % (k + 1), label, acc, "事件沒有 tok=（上線前的事件或取不到用量）"))
            elif isinstance(v, tuple):
                rows.append((role, "r%d" % (k + 1), label, acc, "事件 tok=total:%s（只有總數）" % fmt(v[1])))
                any_total += v[1]
            else:
                charge(acc, v, model)
                rows.append((role, "r%d" % (k + 1), label, acc, "事件 tok="))

    total = bucket()
    for r in rows:
        acc = r[3]
        add(total, acc[:4])
        if acc[4] is not None and not acc[5]:
            total[4] = (total[4] or 0) + acc[4]
            total[6] = [a + b for a, b in zip(total[6], acc[6])]

    def usd(acc):
        if acc[4] is None or acc[5]:
            return "-"
        return "<$0.01" if 0 < acc[4] < 0.005 else "$%.2f" % acc[4]

    out = []
    out.append("| 角色 | 輪次 | 引擎／模型 | 輸入 | 快取讀取 | 快取寫入 | 輸出 | API 參考 | 來源 |")
    out.append("|---|---|---|---:|---:|---:|---:|---:|---|")
    for role, rnd, eng, acc, src in rows:
        out.append("| %s | %s | %s | %s | %s | %s | %s | %s | %s |" % ((role, rnd, eng) + tuple(fmt(v) for v in acc[:4]) + (usd(acc), src)))
    out.append("| **合計** | | | %s | %s | %s | %s | %s | 未計入 lead |" % (tuple(fmt(v) for v in total[:4]) + (usd(total),)))
    out.append("")
    out.append("- 單位 token；輸入不含快取，輸出含推理／思考；引擎沒給的欄位是 -。verify 不用模型，lead 不計入。")
    out.append("- API 參考：照%s換算的美元，只供比較，不是實際帳單（用的是訂閱額度）；長上下文加價沒有算。" % PRICE_NOTE)
    if total[4]:   # 合計金額的組成，看錢花在哪一欄
        part = []
        for name, v in zip(("輸入", "快取讀取", "快取寫入", "輸出"), total[6]):
            pc = v / total[4] * 100
            part.append("%s $%.2f（%s）" % (name, v, "<1%" if 0 < pc < 0.5 else "%d%%" % round(pc)))
        out.append("- 合計金額的組成：" + "、".join(part) + "。")
    out.append("- 唯讀角色只算寫了 DONE 的執行；寫 BLOCKED 的那幾次沒有記用量。")
    if any(r[3][5] for r in rows) or unpriced:
        out.append("- 沒有單價的模型：%s；含這些用量的列金額寫 -，合計金額不含這些列。" % "、".join(sorted(unpriced)))
    if any_total:
        out.append("- 另有 codex 唯讀執行只記到總數 %s（未快取輸入＋輸出），沒有算進合計。" % fmt(any_total))
    for n in notes:
        out.append("- " + n)
    body = "\n".join(out)

    print("%s %s 的用量（bin/usage，%s）" % (proj, slug, time.strftime("%Y-%m-%d %H:%M")))
    print()
    print(body)

    if write:
        stamp = "> 由 `bin/usage %s %s --write` 於 %s 寫入，重跑會整節覆寫。" % (proj, slug, time.strftime("%Y-%m-%d %H:%M"))
        section = "## 用量\n\n%s\n\n%s\n" % (stamp, body)
        with open(task, encoding="utf-8") as f:
            doc = f.read()
        m = re.search(r"^## 用量[ \t]*\n.*?(?=^## |\Z)", doc, flags=re.M | re.S)
        if m:
            doc = doc[:m.start()] + section + ("\n" if m.end() < len(doc) else "") + doc[m.end():]
        else:
            doc = doc.rstrip("\n") + "\n\n" + section
        tmp = task + ".usage.tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            f.write(doc)
        os.replace(tmp, task)
        print()
        print("已寫入：%s 的「## 用量」" % task)


if __name__ == "__main__":
    main()
