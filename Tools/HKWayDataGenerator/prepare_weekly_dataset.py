"""Validate a weekly staging directory and carry forward verified feeder ETA IDs."""

import argparse
import json
import math
import re
from collections import Counter
from pathlib import Path


FILES = (
    "operators", "routes", "journeys", "journey_stops", "stops", "schedules",
    "operator_stop_references", "journey_shapes",
)


def require(condition, message):
    if not condition:
        raise ValueError(message)


def unique(rows, key, name):
    result = {}
    for row in rows:
        identity = key(row)
        require(identity not in result, f"duplicate {name}: {identity}")
        result[identity] = row
    return result


def has_text(value):
    return isinstance(value, str) and bool(value.strip())


def id_key(row):
    require(has_text(row["id"]), f"empty record ID: {row}")
    return row["id"]


def boarding_key(row):
    require(type(row["sequence"]) is int and row["sequence"] >= 0,
            f"invalid stop sequence: {row}")
    return row["journeyId"], row["sequence"]


def reference_key(row):
    # Matches OperatorStopReferenceEntity's SwiftData uniqueness constraint.
    return row["operatorId"], *boarding_key(row)


def route_operators(route):
    return {operator for code in route["operatorIds"] for operator in code.split("+")}


class Dataset:
    def __init__(self, directory):
        self.directory = directory
        self.data = {name: self.read(name) for name in FILES}
        metadata = self.read("dataset_info")
        require(re.fullmatch(r"\d{4}\.\d{2}\.\d{2}(?:\.\d+)?", metadata["version"])
                and has_text(metadata["generatedAt"]), "invalid dataset metadata")
        for name in FILES:
            require(isinstance(self.data[name], list), f"{name}.json is not a list")
        for name in ("operators", "routes", "journeys", "journey_stops", "stops"):
            require(self.data[name], f"empty required file: {name}.json")
        self.operators = unique(self.data["operators"], id_key, "operator")
        self.routes = unique(self.data["routes"], id_key, "route")
        self.journeys = unique(self.data["journeys"], id_key, "journey")
        self.stops = unique(self.data["stops"], id_key, "stop")
        self.boarding = unique(self.data["journey_stops"], boarding_key, "journey stop")
        self.references = unique(self.data["operator_stop_references"], reference_key, "ETA reference")
        self.validate_graph()
        for row in self.references.values():
            self.validate_reference(row)

    def read(self, name):
        return json.loads((self.directory / f"{name}.json").read_text(encoding="utf-8"))

    def validate_graph(self):
        for route_id, route in self.routes.items():
            require(route["operatorIds"] and all(code in self.operators for code in route["operatorIds"]),
                    f"invalid operator on route {route_id}")
        for journey_id, journey in self.journeys.items():
            require(journey["routeId"] in self.routes and has_text(journey["direction"])
                    and journey["originStopId"] in self.stops and journey["destinationStopId"] in self.stops,
                    f"invalid route, direction or endpoint on journey {journey_id}")
        for (journey_id, sequence), boarding in self.boarding.items():
            require(journey_id in self.journeys and boarding["stopId"] in self.stops,
                    f"orphaned journey stop: {journey_id}, {sequence}")
        for row in unique(self.data["schedules"], id_key, "schedule").values():
            require(row["journeyId"] in self.journeys, f"orphaned schedule: {row['id']}")
        shapes = unique(self.data["journey_shapes"], lambda row: row["journeyId"], "journey shape")
        print(f"{self.directory.name}: {len(shapes.keys() - self.journeys.keys())} unmatched journey shapes")

    def validate_reference(self, row):
        operator, journey_id, sequence = reference_key(row)
        identity = (operator, journey_id, sequence)
        journey = self.journeys.get(journey_id)
        boarding = self.boarding.get((journey_id, sequence))
        require(journey and boarding and row["stopId"] in self.stops and boarding["stopId"] == row["stopId"],
                f"ETA reference has no matching journey/stop/sequence: {identity}")
        route = self.routes[journey["routeId"]]
        require(operator in route_operators(route), f"ETA reference operator does not serve route: {identity}")
        require(has_text(row["operatorStopId"]) and has_text(row["operatorDirection"])
                and (has_text(row["operatorServiceType"]) or
                     (operator == "CTB" and row["operatorServiceType"] == "")),
                f"missing ETA identifier: {identity}")
        if operator == "GMB":
            parts = re.fullmatch(r"([0-9]+)\|([0-9]+)", row["operatorServiceType"])
            require(parts and route["id"] == f"gmb-{parts[1]}" and int(parts[2]) == sequence
                    and journey_id == f"{route['id']}-{journey['direction']}"
                    and row["operatorDirection"] == journey["direction"]
                    and row["stopId"] == f"gmb-{row['operatorStopId']}",
                    f"GMB routeId|stopSequence or direction does not match: {identity}")
        if operator == "LRTFeeder":
            require(row["operatorServiceType"] == route["number"] and row["operatorDirection"] in {"O", "I"}
                    and row["operatorStopId"].startswith(f"{route['number']}-"),
                    f"feeder API route, direction or stop ID does not match: {identity}")


def same_feeder_boarding_point(row, baseline, generated):
    journey_id, sequence = boarding_key(row)
    old = baseline.journeys[journey_id]
    new = generated.journeys.get(journey_id)
    fields = ("routeId", "direction", "serviceType", "originStopId", "destinationStopId")
    if not new or any(old.get(field) != new.get(field) for field in fields):
        return False
    route = generated.routes[new["routeId"]]
    if "LRTFeeder" not in route_operators(route) or route["number"] != row["operatorServiceType"]:
        return False
    old_boarding = baseline.boarding[(journey_id, sequence)]
    new_boarding = generated.boarding.get((journey_id, sequence))
    if (not new_boarding or new_boarding["stopId"] != row["stopId"]
            or old_boarding.get("stopPickDrop") != new_boarding.get("stopPickDrop")):
        return False
    old_stop, new_stop = baseline.stops[row["stopId"]], generated.stops[row["stopId"]]
    return all(math.isclose(old_stop[field], new_stop[field], rel_tol=0, abs_tol=1e-7)
               for field in ("latitude", "longitude"))


def check_coverage(baseline, generated):
    def coverage(dataset):
        by_journey = {(operator, journey) for operator, journey, _ in dataset.references}
        by_route = {(operator, dataset.journeys[journey]["routeId"]) for operator, journey in by_journey}
        return by_journey, by_route

    before = Counter(operator for operator, _, _ in baseline.references)
    after = Counter(operator for operator, _, _ in generated.references)
    for operator in sorted(before.keys() | after.keys()):
        print(f"{operator}: {before[operator]} -> {after[operator]} references")
    missing = (before.keys() | {"GMB", "LRTFeeder"}) - after.keys()
    require(not missing, f"operator ETA coverage disappeared: {', '.join(sorted(missing))}")
    old_journeys, old_routes = coverage(baseline)
    new_journeys, new_routes = coverage(generated)
    losses = []
    for operator, journey in sorted(old_journeys - new_journeys):
        current = generated.journeys.get(journey)
        if current and operator in route_operators(generated.routes[current["routeId"]]):
            losses.append(f"{operator} journey {journey}")
    for operator, route in sorted(old_routes - new_routes):
        if route in generated.routes and operator in route_operators(generated.routes[route]):
            losses.append(f"{operator} route {route}")
    require(not losses, f"existing route/journey lost all ETA references ({len(losses)}): {', '.join(losses[:25])}")


def prepare(baseline_dir, output_dir):
    baseline = Dataset(baseline_dir)
    generated = Dataset(output_dir)
    retained = []
    skipped = []
    for key, row in baseline.references.items():
        if row["operatorId"] != "LRTFeeder" or key in generated.references:
            continue
        if same_feeder_boarding_point(row, baseline, generated):
            generated.validate_reference(row)
            generated.references[key] = row
            retained.append(row)
        else:
            skipped.append(key)
    print(f"Feeder references: {len(retained)} retained, {len(skipped)} no longer match")
    for key in skipped:
        print(f"Skipped feeder reference: {key}")
    check_coverage(baseline, generated)
    if retained:
        target = output_dir / "operator_stop_references.json"
        temporary = target.with_suffix(".tmp")
        temporary.write_text(json.dumps(list(generated.references.values()), ensure_ascii=False,
                                        allow_nan=False, indent=2, sort_keys=True) + "\n", encoding="utf-8")
        temporary.replace(target)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("baseline", type=Path)
    parser.add_argument("staged", type=Path)
    args = parser.parse_args()
    if args.baseline.resolve() == args.staged.resolve():
        parser.error("baseline and staging directories must differ")
    try:
        prepare(args.baseline, args.staged)
    except (OSError, TypeError, KeyError, ValueError) as error:
        parser.exit(1, f"Dataset validation failed: {error}\n")
