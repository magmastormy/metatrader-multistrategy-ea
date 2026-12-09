"""Turn one isolated strategy backtest into readable logs, and rank all of them.

Called by run_strategy_sweep.ps1:
    analyze_strategy_sweep.py run <strategy_dir> <tester_log_dir> <strategy> <from> <to> <wall_seconds> [--timed-out]
    analyze_strategy_sweep.py scoreboard <sweep_dir>

Money totals come from the MT5 report. Per-trade detail comes from the tester journal.
"""
import collections
import csv
import datetime as dt
import gzip
import html
import io
import json
import os
import re
import sys

MIN_TRADES = 30  # below this a result says nothing about the strategy

SIM = re.compile(r"^(\d{4}\.\d\d\.\d\d \d\d:\d\d:\d\d)\s+(.*)$")
FILTERED = re.compile(r"^\[[^\]]+\] Filtered: ([A-Z0-9_]+)")
RISK_REJECT = re.compile(r"Risk rejected \|.*?Reason=([^|]+)")
INTENT = re.compile(r"\[INTENT-STAGE\] intent_id=(.+?) \| stage=([^|]+?) \| outcome=([^|]+?) \| reason=([^|]+?) \|")
DECISION = re.compile(r"\[CONSENSUS-DECISION\] .*?conf=([\d.]+).*?intent_id=(.+)$")
RECEIPT = re.compile(r"\[EXECUTION-RECEIPT\] (.+?) \| accepted=true .*?price=([\d.]+) .*?order=(\d+) .*?intent_id=(.+)$")
CLOSED = re.compile(r"Trade Closed \| Symbol: (.+?) \| Ticket: \d+ \| PositionID: (\d+) \| Net Profit: (-?[\d.]+)")
TRIGGER = re.compile(r"^(stop loss|take profit) triggered #(\d+) ")
GOVERNANCE = re.compile(r"\[STRATEGY-GOVERNANCE\] position=\d+ \| outcome=eligible \| strategy=([^|]+?) \|")
ACTIVITY = re.compile(
    r"CONSENSUS-(DECISION|REJECT|VETOED|TIE)|EXECUTION-|AUTHORITY-REJECT|Risk rejected|Trade Closed|"
    r"^deal #|triggered #|SCALP-EXIT|CONSENSUS-DIAG|\[ERROR\]|critical|array out of range|zero divide", re.I)


def generalise(text):
    """Collapse numbers so that the same reason counts as one reason."""
    return re.sub(r"-?\d+(\.\d+)?", "N", text.strip())[:110]


def journal_lines(log_dir, offsets):
    for name in sorted(os.listdir(log_dir)):
        if not re.match(r"^\d{8}\.log$", name):
            continue
        path = os.path.join(log_dir, name)
        start = offsets.get(name, 0)
        if os.path.getsize(path) <= start:
            continue
        with open(path, "rb") as raw:
            raw.seek(start)
            for line in io.TextIOWrapper(raw, encoding="utf-16-le", errors="replace"):
                yield line.rstrip("\r\n").lstrip("\ufeff")


def read_report(path):
    if not os.path.exists(path):
        return None, []
    raw = open(path, "rb").read()
    text = raw.decode("utf-16" if raw[:2] in (b"\xff\xfe", b"\xfe\xff") else "utf-8", "replace")
    rows = []
    for row in re.findall(r"<tr[^>]*>(.*?)</tr>", text, re.S):
        cells = re.findall(r"<t[dh][^>]*>(.*?)</t[dh]>", row, re.S)
        rows.append([html.unescape(re.sub(r"<[^>]+>", "", c)).strip() for c in cells])

    stats = {}
    for row in rows:
        for i, cell in enumerate(row[:-1]):
            if cell.endswith(":"):
                stats[cell[:-1]] = row[i + 1]

    def number(value):
        return float(re.sub(r"[^\d.\-]", "", value.split("(")[0]) or 0)

    deals, header = [], None
    for row in rows:
        if row[:3] == ["Time", "Deal", "Symbol"]:
            header = row
            continue
        if header and len(row) == len(header):
            d = dict(zip(header, row))
            if d["Direction"]:
                d["net"] = number(d["Profit"]) + number(d["Commission"]) + number(d["Swap"])
                deals.append(d)
    return stats, deals


def money_stats(values):
    wins = [v for v in values if v > 0]
    losses = [v for v in values if v <= 0]
    gross_win, gross_loss = sum(wins), -sum(losses)
    return {
        "trades": len(values),
        "net": round(sum(values), 2),
        "win_pct": round(100.0 * len(wins) / len(values), 1) if values else 0.0,
        "avg_win": round(gross_win / len(wins), 2) if wins else 0.0,
        "avg_loss": round(-gross_loss / len(losses), 2) if losses else 0.0,
        "pf": round(gross_win / gross_loss, 2) if gross_loss > 0 else None,
    }


def table(title, groups, key_name, by_key=False):
    out = [f"\n## {title}\n", f"| {key_name} | Trades | Net | Win % | Avg win | Avg loss | PF |", "|---|---|---|---|---|---|---|"]
    for key, values in sorted(groups.items(), key=lambda kv: kv[0] if by_key else sum(kv[1])):
        s = money_stats(values)
        out.append(f"| {key} | {s['trades']} | {s['net']:.2f} | {s['win_pct']} | {s['avg_win']:.2f} | "
                   f"{s['avg_loss']:.2f} | {s['pf'] if s['pf'] is not None else '-'} |")
    return out


def counter_block(title, counter, top=15, empty="None."):
    out = [f"\n## {title}\n"]
    if not counter:
        return out + [empty]
    out += ["| Count | Reason |", "|---|---|"]
    out += [f"| {n} | {k.replace('|', '/')} |" for k, n in counter.most_common(top)]
    return out


def analyze_run(folder, log_dir, strategy, date_from, date_to, wall, timed_out):
    offsets = json.load(open(os.path.join(folder, "offsets.json"), encoding="ascii"))
    filtered, risk_rejects, intents, blocked, consensus = (collections.Counter() for _ in range(5))
    confidence, positions, inputs, minutes, other_strategies = {}, {}, [], set(), collections.Counter()
    triggers, seen_intents, finished = {}, set(), False

    with gzip.open(os.path.join(folder, "journal.log.gz"), "wt", encoding="utf-8") as full, \
         open(os.path.join(folder, "activity.log"), "w", encoding="utf-8") as activity:
        for line in journal_lines(log_dir, offsets):
            full.write(line + "\n")
            message = line.split("\t")[-1]
            if "final balance" in message:
                finished = True
            stamp = SIM.match(message)
            if not stamp:
                if message.startswith("  ") and "=" in message:
                    inputs.append(message.strip())
                continue
            when, body = stamp.group(1), stamp.group(2).strip()

            if "[COMPOUNDING-TIER-HEARTBEAT]" in body:
                minutes.add(when[:16])
                continue
            m = FILTERED.match(body)
            if m:
                filtered[m.group(1)] += 1
                continue
            m = INTENT.search(body)
            if m:
                intent, stage, outcome, reason = m.groups()
                reason = reason.split(" reservation=")[0]
                key = (intent, stage, outcome, generalise(reason))
                if key not in seen_intents:
                    seen_intents.add(key)
                    intents[f"{stage} / {outcome} / {generalise(reason)}"] += 1
                continue
            if ACTIVITY.search(body):
                activity.write(f"{when}  {body}\n")

            m = DECISION.search(body)
            if m:
                confidence[m.group(2)] = float(m.group(1))
                consensus["decision"] += 1
            elif "[CONSENSUS-REJECT]" in body or "[CONSENSUS-VETOED]" in body:
                parts = body.split("|")
                consensus[generalise(parts[1] if len(parts) > 1 else body)] += 1
            m = RISK_REJECT.search(body)
            if m:
                risk_rejects[generalise(m.group(1))] += 1
            if "[EXECUTION-BLOCKED]" in body:
                blocked["execution: " + generalise(body.split("reason=")[-1])] += 1
            if "[AUTHORITY-REJECT]" in body and "below broker min" in body:
                blocked["authority: sized below broker minimum lot"] += 1
            m = RECEIPT.search(body)
            if m:
                symbol, price, order, intent = m.groups()
                positions[order] = {"position": order, "symbol": symbol.strip(), "entry_time": when,
                                    "entry_price": price, "decision_conf": confidence.get(intent, ""),
                                    "side": "", "exit_time": "", "exit": "open at end", "net": None}
            m = TRIGGER.match(body)
            if m:
                triggers[m.group(2)] = m.group(1)
            m = CLOSED.search(body)
            if m and m.group(2) in positions:
                p = positions[m.group(2)]
                p["exit_time"], p["net"] = when, float(m.group(3))
                kind = triggers.get(m.group(2))
                if kind == "take profit":
                    p["exit"] = "take profit"
                elif kind == "stop loss":
                    p["exit"] = "stop in profit (trail/breakeven)" if p["net"] > 0 else "stop loss"
                else:
                    p["exit"] = "closed by EA"
            m = GOVERNANCE.search(body)
            if m and m.group(1).strip() != strategy:
                other_strategies[m.group(1).strip()] += 1

    trades = list(positions.values())
    with open(os.path.join(folder, "inputs.txt"), "w", encoding="utf-8") as f:
        f.write("\n".join(inputs) + "\n")

    stats, deals = read_report(os.path.join(folder, "report.htm"))
    sides = {d["Order"]: d["Type"] for d in deals if d["Direction"] == "in"}
    for p in trades:
        p["side"] = sides.get(p["position"], "")
    exits = [d for d in deals if d["Direction"] != "in"]
    # Commission can be charged on the opening deal, so total over all deals.
    report_net = round(sum(d["net"] for d in deals), 2)

    expected = int((dt.datetime.strptime(date_to, "%Y.%m.%d") -
                    dt.datetime.strptime(date_from, "%Y.%m.%d")).total_seconds() // 60)
    missing = max(0, expected - len(minutes))
    problems = []
    if timed_out:
        problems.append("timed out")
    if not finished:
        problems.append("no 'final balance' line: the test did not finish")
    if stats is None:
        problems.append("no MT5 report")
    if missing > expected * 0.005:
        problems.append(f"{missing} of {expected} simulated minutes missing")
    if other_strategies and strategy != "Full EA":
        problems.append("trades attributed to other strategies: " + ", ".join(other_strategies))
    status = "ok" if not problems else "INVALID: " + "; ".join(problems)

    overall = money_stats([d["net"] for d in exits])
    overall["net"] = report_net
    if problems:
        verdict = "invalid run"
    elif overall["trades"] == 0:
        verdict = "no trades"
    elif overall["trades"] < MIN_TRADES:
        verdict = "too few trades"
    elif report_net > 0 and (overall["pf"] is None or overall["pf"] >= 1.1):
        verdict = "profitable"
    elif report_net < 0:
        verdict = "losing"
    else:
        verdict = "break-even"

    by_symbol, by_side, by_exit, by_hour, by_conf = (collections.defaultdict(list) for _ in range(5))
    for d in exits:
        by_symbol[d["Symbol"]].append(d["net"])
        # A closing sell deal closes a buy position.
        by_side["long" if d["Type"] == "sell" else "short"].append(d["net"])
    for p in trades:
        if p["net"] is None:
            continue
        by_exit[p["exit"]].append(p["net"])
        hour = int(p["entry_time"][11:13])
        by_hour[f"{hour // 4 * 4:02d}-{hour // 4 * 4 + 3:02d}h"].append(p["net"])
        c = p["decision_conf"]
        by_conf["unknown" if c == "" else f"{int(c * 20) / 20:.2f}+"].append(p["net"])

    with open(os.path.join(folder, "trades.csv"), "w", newline="", encoding="utf-8") as f:
        fields = ["position", "symbol", "side", "entry_time", "entry_price", "decision_conf", "exit_time", "exit", "net"]
        writer = csv.DictWriter(f, fieldnames=fields, extrasaction="ignore")
        writer.writeheader()
        writer.writerows(sorted(trades, key=lambda p: p["entry_time"]))

    drawdown = (stats or {}).get("Equity Drawdown Maximal", "")
    result = {
        "strategy": strategy, "from": date_from, "to": date_to, "verdict": verdict, "status": status,
        "wall_seconds": wall, "missing_minutes": missing, "max_drawdown": drawdown,
        "by_symbol": {k: round(sum(v), 2) for k, v in by_symbol.items()},
        "signals_reaching_consensus": sum(consensus.values()), "decisions": consensus["decision"],
        "main_blocker": (risk_rejects + blocked).most_common(1)[0][0] if (risk_rejects or blocked) else "",
        **overall,
    }

    md = [f"# {strategy}", "",
          f"Window {date_from} to {date_to}. Run status: **{status}**. Verdict: **{verdict}**.",
          f"Simulated minutes missing: {missing} of {expected}. Wall time: {wall} s.", "",
          f"- Net profit: **{report_net:.2f}** on 10000",
          f"- Closing deals: {overall['trades']} | win {overall['win_pct']}% | profit factor "
          f"{overall['pf'] if overall['pf'] is not None else '-'}",
          f"- Average win {overall['avg_win']:.2f} | average loss {overall['avg_loss']:.2f}",
          f"- Max equity drawdown: {drawdown or 'n/a'}",
          f"- Journal trades matched: {sum(p['net'] is not None for p in trades)} of {len(trades)} entries"]
    md += table("By symbol", by_symbol, "Symbol")
    md += table("Long vs short", by_side, "Side")
    md += table("How trades ended", by_exit, "Exit")
    md += table("By entry hour (server time)", by_hour, "Hours", by_key=True)
    md += table("By decision confidence", by_conf, "Confidence", by_key=True)
    md += counter_block("Why the strategy did not signal", filtered,
                        empty="This strategy does not log its own filter reasons.")
    md += counter_block("Consensus outcomes", consensus)
    md += counter_block("Rejected by risk checks", risk_rejects)
    md += counter_block("Blocked at execution", blocked)
    md += counter_block("Pipeline stages (counted once per intent)", intents, 20)
    with open(os.path.join(folder, "summary.md"), "w", encoding="utf-8") as f:
        f.write("\n".join(md) + "\n")
    with open(os.path.join(folder, "result.json"), "w", encoding="utf-8") as f:
        json.dump(result, f, indent=1)
    # An invalid run is retried on the next sweep with the same -Name.
    if problems:
        os.replace(os.path.join(folder, "result.json"), os.path.join(folder, "result.invalid.json"))
    print(f"  {strategy}: {verdict} | net {report_net:.2f} | deals {overall['trades']} | {status}")


def scoreboard(sweep):
    results = []
    for entry in sorted(os.listdir(sweep)):
        for name in ("result.json", "result.invalid.json"):
            path = os.path.join(sweep, entry, name)
            if os.path.exists(path):
                results.append(dict(json.load(open(path, encoding="utf-8")), folder=entry))
                break
    if not results:
        return
    results.sort(key=lambda r: (r["trades"] < MIN_TRADES, -r["net"]))
    fx = lambda r: sum(v for k, v in r["by_symbol"].items() if "Index" not in k)
    synth = lambda r: sum(v for k, v in r["by_symbol"].items() if "Index" in k)

    columns = ["strategy", "verdict", "net", "pf", "trades", "win_pct", "avg_win", "avg_loss", "forex_net",
               "synthetic_net", "max_drawdown", "signals_reaching_consensus", "main_blocker", "status"]
    with open(os.path.join(sweep, "scoreboard.csv"), "w", newline="", encoding="utf-8") as f:
        writer = csv.DictWriter(f, fieldnames=columns, extrasaction="ignore")
        writer.writeheader()
        for r in results:
            writer.writerow(dict(r, forex_net=round(fx(r), 2), synthetic_net=round(synth(r), 2)))

    md = ["# Strategy scoreboard", "",
          f"Window {results[0]['from']} to {results[0]['to']}. Each strategy ran alone, from a cold start, on 10000.",
          f"Strategies with fewer than {MIN_TRADES} closing deals are listed last: too few to judge.",
          "One window is a lead to follow, not proof. Confirm on a second window before keeping or cutting.", "",
          "| Strategy | Verdict | Net | PF | Deals | Win % | Forex net | Synthetic net | Log |",
          "|---|---|---|---|---|---|---|---|---|"]
    for r in results:
        md.append(f"| {r['strategy']} | {r['verdict']} | {r['net']:.2f} | {r['pf'] if r['pf'] is not None else '-'} | "
                  f"{r['trades']} | {r['win_pct']} | {fx(r):.2f} | {synth(r):.2f} | [summary]({r['folder']}/summary.md) |")
    with open(os.path.join(sweep, "SCOREBOARD.md"), "w", encoding="utf-8") as f:
        f.write("\n".join(md) + "\n")


if __name__ == "__main__":
    if sys.argv[1] == "scoreboard":
        scoreboard(sys.argv[2])
    else:
        a = sys.argv[2:]
        analyze_run(a[0], a[1], a[2], a[3], a[4], int(a[5]), "--timed-out" in a)
