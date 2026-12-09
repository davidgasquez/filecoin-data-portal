# asset.description = Reward stream earnings and Claim payouts per recipient.

# asset.depends = raw.riba_eth_logs_decoded

# asset.materialization = dataframe
# asset.keep_existing_on_failure = true

# asset.column = height | Last tipset height of the reward actor checkpoint interval.
# asset.column = stream_id | Reward stream ID.
# asset.column = recipient_id | Recipient actor ID.
# asset.column = wallet | Recipient 0x address, ID-masked without delegated address.
# asset.column = earned_atto_fil | Rewards earned in the interval, in attoFIL.
# asset.column = claimed_atto_fil | Rewards paid out by Claim at the height, in attoFIL.

# asset.not_null = height
# asset.not_null = stream_id
# asset.not_null = recipient_id
# asset.not_null = wallet
# asset.not_null = earned_atto_fil
# asset.not_null = claimed_atto_fil
# asset.unique = height, stream_id, recipient_id
# asset.assert = earned_atto_fil >= 0
# asset.assert = claimed_atto_fil >= 0
# asset.assert = earned_atto_fil + claimed_atto_fil > 0

import base64
import datetime as dt
import itertools
import os
import time
from collections import Counter
from typing import Any

import httpx
import polars as pl

import fdp
from fdp.api import table_exists

GENESIS = 1598306400
ACTIVATION = dt.date(2026, 10, 19)
RPC_URLS = [
    url.strip()
    for url in os.getenv(
        "FDP_FILECOIN_RPC_URLS",
        "https://filfox.info/rpc/v1,https://api.node.glif.io/rpc/v1",
    ).split(",")
    if url.strip()
]
USER_AGENT = (
    "filecoin-data-portal (+https://github.com/davidgasquez/filecoin-data-portal)"
)
SRA_EVENTS = (
    "OrchestratorAdmitted",
    "OrchestratorWalletReplaced",
    "OrchestratorRemoved",
)
SCHEMA = {
    "height": pl.Int64,
    "stream_id": pl.Int64,
    "recipient_id": pl.Int64,
    "wallet": pl.String,
    "earned_atto_fil": pl.Decimal(38, 0),
    "claimed_atto_fil": pl.Decimal(38, 0),
}


def rpc(client: httpx.Client, method: str, *params) -> Any:
    error = None
    for url in RPC_URLS:
        for attempt in range(4):
            payload = {"jsonrpc": "2.0", "id": 1, "method": method, "params": params}
            try:
                body = client.post(url, json=payload).raise_for_status().json()
            except httpx.HTTPError as e:
                error = e
                time.sleep(2**attempt)
                continue
            if "error" not in body:
                return body["result"]
            error = RuntimeError(f"{method}{params}: {body['error']}")
            break
    raise error or RuntimeError("No RPC URLs")


def day_height(day: dt.date) -> int:
    midnight = dt.datetime.combine(day, dt.time(), dt.UTC)
    return (int(midnight.timestamp()) - GENESIS) // 30


def height_day(height: int) -> dt.date:
    return dt.datetime.fromtimestamp(GENESIS + height * 30, dt.UTC).date()


def unpack(value: str | dict) -> bytes:
    text = value["/"]["bytes"] if isinstance(value, dict) else value
    return base64.b64decode(text + "=" * (-len(text) % 4))


def bigint(raw: bytes) -> int:
    return int.from_bytes(raw[1:]) * (-1 if raw[:1] == b"\x01" else 1)


def actor_id(address: dict) -> int:
    return sum((b & 0x7F) << (7 * i) for i, b in enumerate(unpack(address)[1:]))


def cbor(raw: bytes) -> Any:
    info = raw[0] & 31
    size = 0 if info < 24 else 1 << (info - 24)
    n = int.from_bytes(raw[1 : 1 + size]) if size else info
    return n if raw[0] >> 5 == 0 else raw[1 + size : 1 + size + n]


def owed(client: httpx.Client, height: int, nodes: dict) -> Counter:
    tipset = rpc(client, "Filecoin.ChainGetTipSetAfterHeight", height, [])
    state = rpc(client, "Filecoin.StateReadState", "f02", tipset["Cids"])["State"]
    out = Counter()
    if "StreamsRoot" not in state:
        return out
    cid = state["StreamsRoot"]["/"]
    if cid not in nodes:
        nodes[cid] = rpc(client, "Filecoin.ChainGetNode", f"/ipfs/{cid}")["Obj"]
    streams, tombstones, _ = nodes[cid]
    pool = {row["ID"]: int(row["Amount"]) for row in state.get("Accrued") or []}
    payables = list(tombstones)
    for stream_id, _, distribution in streams:
        if distribution:
            _, shares, payable, claimed = distribution
            total = sum(share for _, share in shares)
            if total:
                for recipient, share in shares:
                    accrued = pool.get(stream_id, 0)
                    out[stream_id, actor_id(recipient)] += accrued * share // total
            for recipient, amount in claimed:
                out[stream_id, actor_id(recipient)] -= bigint(unpack(amount))
            payables.append([stream_id, payable])
    for stream_id, payable in payables:
        for recipient, amount in payable:
            out[stream_id, actor_id(recipient)] += bigint(unpack(amount))
    return out


def claims(client: httpx.Client, days: list[dt.date]) -> dict[int, Counter]:
    out = {}
    for day in days:
        window = {"addresses": ["f02"], "fromHeight": day_height(day)}
        window["toHeight"] = window["fromHeight"] + 2879
        for event in rpc(client, "Filecoin.GetActorEventsRaw", window) or []:
            entries = {e["Key"]: cbor(unpack(e["Value"])) for e in event["entries"]}
            if event["reverted"] or entries["$type"] != b"claim-payout":
                continue
            key = (entries["stream-id"], entries["recipient"])
            out.setdefault(event["height"], Counter())[key] += bigint(entries["amount"])
    return out


def wallet(client: httpx.Client, recipient_id: int) -> str:
    actor = rpc(client, "Filecoin.StateGetActor", f"f0{recipient_id}", [])
    address = actor.get("DelegatedAddress") or ""
    if not address.startswith("f410f"):
        return f"0xff{recipient_id:038x}"
    text = address[5:].upper()
    return "0x" + base64.b32decode(text + "=" * (-len(text) % 8))[:20].hex()


def reward_streams() -> pl.DataFrame:
    yesterday = dt.datetime.now(dt.UTC).date() - dt.timedelta(days=1)
    with fdp.db_connection(read_only=True) as conn:
        changes = [
            row[0]
            for row in conn.execute(
                "select distinct block_number from raw.riba_eth_logs_decoded "
                "where contract_name = 'service_rewards_actor' and event_name in ?",
                [SRA_EVENTS],
            ).fetchall()
        ]
        ((riba_end,),) = conn.execute(
            "select max(block_number) from raw.riba_eth_logs_decoded"
        ).fetchall()
        existing = pl.DataFrame(schema=SCHEMA)
        if table_exists(conn, "raw", "rpc_reward_streams"):
            existing = conn.sql("select * from raw.rpc_reward_streams").pl()

    if riba_end is None:
        return existing
    first = ACTIVATION
    if not existing.is_empty():
        first = height_day(existing.select(pl.max("height")).item())
        first += dt.timedelta(days=1)
    last = min(yesterday, height_day(riba_end))
    days = [first + dt.timedelta(days=i) for i in range((last - first).days + 1)]
    if not days:
        return existing
    low, high = day_height(days[0]), day_height(days[-1] + dt.timedelta(days=1))

    rows, nodes, wallets = [], {}, {}
    with httpx.Client(timeout=120, headers={"User-Agent": USER_AGENT}) as client:
        paid_at = claims(client, days)
        cuts = {day_height(day) for day in days} | {low, high}
        cuts |= {h + d for h in changes for d in (0, 1)} | {h + 1 for h in paid_at}
        cuts = sorted(h for h in cuts if low <= h <= high)
        before = owed(client, low, nodes)
        for _, end in itertools.pairwise(cuts):
            after = owed(client, end, nodes)
            paid = paid_at.get(end - 1, Counter())
            for key in after.keys() | before.keys() | paid.keys():
                earned = after[key] - before[key] + paid[key]
                if earned or paid[key]:
                    if key[1] not in wallets:
                        wallets[key[1]] = wallet(client, key[1])
                    rows.append({
                        "height": end - 1,
                        "stream_id": key[0],
                        "recipient_id": key[1],
                        "wallet": wallets[key[1]],
                        "earned_atto_fil": earned,
                        "claimed_atto_fil": paid[key],
                    })
            before = after

    return pl.concat([pl.DataFrame(rows, schema=SCHEMA), existing]).sort(
        ["height", "stream_id", "recipient_id"], descending=[True, False, False]
    )
