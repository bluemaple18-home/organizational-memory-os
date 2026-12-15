#!/usr/bin/env python3
"""公司 Jira ACL 入口；可信 Host 尚未接入時拒絕 bearer 與資料讀取。"""

from __future__ import annotations

import argparse
import json
from pathlib import Path


def main(argv: list[str] | None = None, **_unused: object) -> int:
    parser = argparse.ArgumentParser(description="固定 12 票公司 Jira 授權入口")
    parser.add_argument("--store", type=Path, required=True)
    parser.parse_args(argv)
    print(json.dumps({"status": "BLOCKED", "reason": "TRUSTED_COMPANY_HOST_UNAVAILABLE",
                      "activation": "BLOCKED", "authority_attested": False,
                      "downstream_eligible": False, "company_release": "NO_GO",
                      "publishing": "DISABLED", "issue_count": 0}, ensure_ascii=False))
    return 3


if __name__ == "__main__":
    raise SystemExit(main())
