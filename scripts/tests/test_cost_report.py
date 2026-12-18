from datetime import date
from typing import Any

import pytest

import cost_report
from cost_report import UNTAGGED, build_report, render, tag_spend

TODAY = date(2026, 12, 18)


def group(key: str, amount: float) -> dict[str, Any]:
    return {"Keys": [key], "Metrics": {"UnblendedCost": {"Amount": str(amount), "Unit": "USD"}}}


class FakeCe:
    """Answers get_cost_and_usage from canned pages and records every request."""

    def __init__(self, tag_pages: list[list[dict[str, Any]]], purchase_pages: list[list[dict[str, Any]]]) -> None:
        self.tag_pages = tag_pages
        self.purchase_pages = purchase_pages
        self.requests: list[dict[str, Any]] = []

    def get_cost_and_usage(self, **kwargs: Any) -> dict[str, Any]:
        self.requests.append(kwargs)
        pages = self.tag_pages if kwargs["GroupBy"][0]["Type"] == "TAG" else self.purchase_pages
        index = int(kwargs.get("NextPageToken", "0"))
        response: dict[str, Any] = {"ResultsByTime": [{"Groups": pages[index]}]}
        if index + 1 < len(pages):
            response["NextPageToken"] = str(index + 1)
        return response


def make_ce() -> FakeCe:
    return FakeCe(
        tag_pages=[
            [group("team$platform", 600.0), group("team$payments", 300.0)],
            [group("team$", 100.0)],  # second page: spend without the tag
        ],
        purchase_pages=[[group("On Demand Instances", 300.0), group("Spot Instances", 700.0)]],
    )


def test_tag_spend_strips_the_key_and_names_untagged_spend() -> None:
    spend = tag_spend(make_ce(), date(2026, 11, 18), TODAY, "team")
    assert spend == {"platform": 600.0, "payments": 300.0, UNTAGGED: 100.0}


def test_tag_spend_follows_pages() -> None:
    ce = make_ce()
    tag_spend(ce, date(2026, 11, 18), TODAY, "team")
    assert [r.get("NextPageToken") for r in ce.requests] == [None, "1"]


def test_report_computes_shares() -> None:
    report = build_report(make_ce(), 30, "team", TODAY)
    assert report.total == 1000.0
    assert report.untagged_percent == 10.0
    assert report.spot_percent == 70.0
    assert report.ec2_total == 1000.0
    assert list(report.by_tag) == ["platform", "payments", UNTAGGED]  # biggest first


def test_report_asks_for_the_right_period_and_filters() -> None:
    ce = make_ce()
    build_report(ce, 30, "team", TODAY)
    period = ce.requests[0]["TimePeriod"]
    assert period == {"Start": "2026-11-18", "End": "2026-12-18"}
    ec2 = ce.requests[-1]
    assert ec2["Filter"]["Dimensions"]["Values"] == [cost_report.EC2_COMPUTE]
    assert ec2["GroupBy"] == [{"Type": "DIMENSION", "Key": "PURCHASE_TYPE"}]


def test_empty_account_gives_zero_not_a_crash() -> None:
    report = build_report(FakeCe([[]], [[]]), 30, "team", TODAY)
    assert report.total == 0.0 and report.untagged_percent == 0.0 and report.spot_percent == 0.0


def test_render_shows_every_tag_and_both_shares() -> None:
    text = render(build_report(make_ce(), 30, "team", TODAY))
    assert "platform" in text and "payments" in text and UNTAGGED in text
    assert "Untagged share of the spend: 10.0%" in text
    assert "Spot share of the EC2 instance spend (1000.00 USD): 70.0%" in text


@pytest.mark.parametrize(("limit", "expected"), [(5.0, 1), (10.0, 0), (50.0, 0)])
def test_untagged_gate(monkeypatch: pytest.MonkeyPatch, limit: float, expected: int) -> None:
    import sys
    import types

    fake_boto3 = types.SimpleNamespace(client=lambda *a, **k: make_ce())
    monkeypatch.setitem(sys.modules, "boto3", fake_boto3)
    monkeypatch.setattr(cost_report, "date", types.SimpleNamespace(today=lambda: TODAY))
    assert cost_report.main(["--max-untagged-percent", str(limit)]) == expected
