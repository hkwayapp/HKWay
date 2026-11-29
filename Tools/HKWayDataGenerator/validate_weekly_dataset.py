"""Validate a staged snapshot before the weekly workflow can publish it."""

import json
import re
import sys
from collections import Counter
from datetime import datetime
from pathlib import Path


TABLES = {
    "operators": ("id",),
    "routes": ("id", "operatorIds"),
    "journeys": ("id", "routeId"),
    "journey_stops": ("journeyId", "stopId", "sequence"),
    "stops": ("id",),
    "schedules": (),
    "operator_stop_references": ("operatorId", "journeyId", "stopId", "sequence"),
}


def read(directory, name):
    with (directory / f"{name}.json").open(encoding="utf-8") as file:
        return json.load(file)


def check_floor(name, previous, current):
    # A large reduction may be legitimate, but requires review before publication.
    if current * 100 < previous * 95:
        raise ValueError(f"{name}: suspicious drop from {previous} to {current}")


def fares(journey):
    full = journey.get("adultFullFareCents")
    if full is not None and (type(full) is not int or full < 0):
        raise ValueError(f"journeys: invalid full fare on {journey['id']}")
    rows = journey.get("sectionFareTiers")
    if rows is not None and not isinstance(rows, list):
        raise ValueError(f"journeys: invalid section fares on {journey['id']}")
    tiers = {}
    for row in rows or []:
        sequence, cents = row["boardingStopSequence"], row["fareCents"]
        if (type(sequence) is not int or sequence < 0 or sequence in tiers
                or type(cents) is not int or cents < 0):
            raise ValueError(f"journeys: invalid or duplicate section fare on {journey['id']}")
        tiers[sequence] = cents
    return full, tiers


def check_fare_changes(previous, current):
    old_journeys = {row["id"]: row for row in previous}
    changed = []
    for row in current:
        new_full, new_tiers = fares(row)
        old = old_journeys.get(row["id"])
        if old is None:
            continue
        old_full, old_tiers = fares(old)
        if (old_full is not None and new_full is None) or old_tiers.keys() - new_tiers.keys():
            raise ValueError(f"journeys: fare data disappeared on {row['id']}")
        same_service = all(old.get(key) == row.get(key) and row.get(key) is not None
                           for key in ("routeId", "direction", "originStopId", "destinationStopId", "serviceType"))
        if same_service and (old_full, old_tiers) != (new_full, new_tiers):
            changed.append(row["id"])
    return changed


def validate(baseline, staged):
    tables = {}
    for name, keys in TABLES.items():
        previous, current = read(baseline, name), read(staged, name)
        if not isinstance(previous, list) or not isinstance(current, list):
            raise ValueError(f"{name}: expected a JSON array")
        # The generator intentionally exports no schedules today.
        if name != "schedules" and not current:
            raise ValueError(f"{name}: required dataset is empty")
        if any(not isinstance(row, dict) or not row.keys() >= set(keys) for row in current):
            raise ValueError(f"{name}: invalid record structure")
        check_floor(name, len(previous), len(current))
        tables[name] = current
        print(f"{name}: {len(previous)} -> {len(current)}")

    old_refs = Counter(row["operatorId"] for row in read(baseline, "operator_stop_references"))
    new_refs = Counter(row["operatorId"] for row in tables["operator_stop_references"])
    for operator, previous in old_refs.items():
        check_floor(f"{operator} stop references", previous, new_refs[operator])

    route_ids = {row["id"] for row in tables["routes"]}
    journey_ids = {row["id"] for row in tables["journeys"]}
    stop_ids = {row["id"] for row in tables["stops"]}
    if any(row["routeId"] not in route_ids for row in tables["journeys"]):
        raise ValueError("journeys: unresolved route")
    for name in ("journey_stops", "operator_stop_references"):
        if any(row["journeyId"] not in journey_ids or row["stopId"] not in stop_ids
               for row in tables[name]):
            raise ValueError(f"{name}: unresolved journey or stop")

    manifest = read(staged, "dataset_info")
    previous_manifest = read(baseline, "dataset_info")
    required_keys = {"version", "generatedAt"}
    fare_key = "fareDataUpdatedAt"
    if (not isinstance(manifest, dict)
            or not required_keys <= manifest.keys() <= (required_keys | {fare_key})):
        raise ValueError("dataset_info: incompatible manifest keys")
    if not re.fullmatch(r"\d{4}\.\d{2}\.\d{2}", manifest["version"]):
        raise ValueError("dataset_info: incompatible version format")
    if not isinstance(manifest["generatedAt"], str):
        raise ValueError("dataset_info: invalid generation timestamp")
    generated = datetime.fromisoformat(manifest["generatedAt"].replace("Z", "+00:00"))
    if generated.tzinfo is None or generated.strftime("%Y.%m.%d") != manifest["version"]:
        raise ValueError("dataset_info: inconsistent generation timestamp")

    changed_fares = check_fare_changes(read(baseline, "journeys"), tables["journeys"])
    if fare_key in manifest:
        value = manifest[fare_key]
        if not isinstance(value, str) or value != previous_manifest.get(fare_key):
            raise ValueError("dataset_info: fareDataUpdatedAt cannot be introduced or overwritten here")
        updated = datetime.fromisoformat(value.replace("Z", "+00:00"))
        if updated.tzinfo is None or updated > generated:
            raise ValueError("dataset_info: invalid fare update timestamp")
        if changed_fares:
            raise ValueError("dataset_info: fareDataUpdatedAt cannot be carried forward after a verified fare change")
    elif fare_key in previous_manifest:
        if not changed_fares:
            raise ValueError("dataset_info: fareDataUpdatedAt disappeared without a verified fare change")
        print(f"dataset_info: fare update date omitted after fare changes on {len(changed_fares)} existing journeys")


if __name__ == "__main__":
    try:
        validate(Path(sys.argv[1]), Path(sys.argv[2]))
    except (OSError, ValueError, TypeError, KeyError) as error:
        sys.exit(f"Publication blocked: {error}")
