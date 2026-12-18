#!/usr/bin/env python3
"""Cost report from AWS Cost Explorer.

Shows the spend of the last N days by one cost allocation tag (default: team), how much of it
has no tag, and the share of Spot in the EC2 instance spend. Tagged spend is what lets you
charge a cluster back to the teams that use it. The Spot share shows whether Karpenter is
actually buying Spot.

Cost Explorer needs the tags to be active cost allocation tags, and every Cost Explorer
request costs a small fee. Cost data lags by about a day.
"""

from __future__ import annotations

import argparse
import json
import sys
from dataclasses import asdict, dataclass
from datetime import date, timedelta
from typing import Any

EC2_COMPUTE = "Amazon Elastic Compute Cloud - Compute"
SPOT = "Spot Instances"
UNTAGGED = "(untagged)"


@dataclass
class Report:
    start: str
    end: str
    tag_key: str
    total: float
    by_tag: dict[str, float]
    untagged_percent: float
    ec2_total: float
    spot_percent: float


def _pages(call: Any, **kwargs: Any) -> list[dict[str, Any]]:
    """Follow NextPageToken until Cost Explorer has no more pages."""
    results: list[dict[str, Any]] = []
    token: str | None = None
    while True:
        page = call(**kwargs, **({"NextPageToken": token} if token else {}))
        results.extend(page["ResultsByTime"])
        token = page.get("NextPageToken")
        if not token:
            return results


def _sum_groups(results: list[dict[str, Any]]) -> dict[str, float]:
    totals: dict[str, float] = {}
    for period in results:
        for group in period["Groups"]:
            key = group["Keys"][0]
            amount = float(group["Metrics"]["UnblendedCost"]["Amount"])
            totals[key] = totals.get(key, 0.0) + amount
    return totals


def tag_spend(ce: Any, start: date, end: date, tag_key: str) -> dict[str, float]:
    """Spend by tag value. Cost Explorer returns keys like team$platform, and team$ for no tag."""
    results = _pages(
        ce.get_cost_and_usage,
        TimePeriod={"Start": start.isoformat(), "End": end.isoformat()},
        Granularity="MONTHLY",
        Metrics=["UnblendedCost"],
        GroupBy=[{"Type": "TAG", "Key": tag_key}],
    )
    spend: dict[str, float] = {}
    for key, amount in _sum_groups(results).items():
        value = key.split("$", 1)[1] if "$" in key else key
        spend[value or UNTAGGED] = spend.get(value or UNTAGGED, 0.0) + amount
    return spend


def purchase_spend(ce: Any, start: date, end: date) -> dict[str, float]:
    """EC2 instance spend by purchase option: On Demand, Spot, Reserved, and so on."""
    results = _pages(
        ce.get_cost_and_usage,
        TimePeriod={"Start": start.isoformat(), "End": end.isoformat()},
        Granularity="MONTHLY",
        Metrics=["UnblendedCost"],
        Filter={"Dimensions": {"Key": "SERVICE", "Values": [EC2_COMPUTE]}},
        GroupBy=[{"Type": "DIMENSION", "Key": "PURCHASE_TYPE"}],
    )
    return _sum_groups(results)


def _percent(part: float, whole: float) -> float:
    return round(100 * part / whole, 1) if whole > 0 else 0.0


def build_report(ce: Any, days: int, tag_key: str, today: date) -> Report:
    start, end = today - timedelta(days=days), today
    by_tag = tag_spend(ce, start, end, tag_key)
    total = sum(by_tag.values())
    ec2 = purchase_spend(ce, start, end)
    ec2_total = sum(ec2.values())
    return Report(
        start=start.isoformat(),
        end=end.isoformat(),
        tag_key=tag_key,
        total=round(total, 2),
        by_tag={k: round(v, 2) for k, v in sorted(by_tag.items(), key=lambda kv: -kv[1])},
        untagged_percent=_percent(by_tag.get(UNTAGGED, 0.0), total),
        ec2_total=round(ec2_total, 2),
        spot_percent=_percent(ec2.get(SPOT, 0.0), ec2_total),
    )


def render(report: Report) -> str:
    lines = [f"Cost from {report.start} to {report.end}, by tag '{report.tag_key}' (USD)", ""]
    width = max([len(k) for k in report.by_tag] + [len("total")])
    for key, amount in report.by_tag.items():
        lines.append(f"  {key:<{width}}  {amount:>10.2f}  {_percent(amount, report.total):>5.1f}%")
    lines.append(f"  {'total':<{width}}  {report.total:>10.2f}")
    lines.append("")
    lines.append(f"Untagged share of the spend: {report.untagged_percent}%")
    lines.append(f"Spot share of the EC2 instance spend ({report.ec2_total:.2f} USD): {report.spot_percent}%")
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--days", type=int, default=30, help="how many days back, default 30")
    parser.add_argument("--tag", default="team", help="cost allocation tag key to group by, default team")
    parser.add_argument("--json", action="store_true", help="print JSON instead of a table")
    parser.add_argument(
        "--max-untagged-percent",
        type=float,
        help="exit with 1 when more than this share of the spend has no tag",
    )
    args = parser.parse_args(argv)

    import boto3  # imported here so the tests need no AWS libraries

    ce = boto3.client("ce", region_name="us-east-1")  # Cost Explorer has one endpoint
    report = build_report(ce, args.days, args.tag, date.today())
    print(json.dumps(asdict(report), indent=2) if args.json else render(report))
    if args.max_untagged_percent is not None and report.untagged_percent > args.max_untagged_percent:
        print(f"untagged spend is {report.untagged_percent}%, above {args.max_untagged_percent}%", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
