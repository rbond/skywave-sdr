"""Build Skywave's offline aircraft index from a public FAA releasable archive.

Reads only N-number, Mode S address, registration status, year, and the FAA
make/model reference. Owner, address, serial number, and other fields are
never included in the derived database. Accepts FAA MASTER.txt or a mirror
that splits the same file into MASTER-1.txt through MASTER-9.txt.
"""

import argparse
import csv
import io
from pathlib import Path
import re
import sqlite3
import tempfile
import zipfile


FAA_SOURCE = "https://registry.faa.gov/database/ReleasableAircraft.zip"
REFERENCE_FIELDS = ("CODE", "MFR", "MODEL")
MASTER_FIELDS = ("N-NUMBER", "MODE S CODE HEX", "MODE S CODE", "STATUS CODE", "MFR MDL CODE", "YEAR MFR")
N_NUMBER = re.compile(r"N?[1-9][0-9]{0,4}[A-HJ-NP-Z]{0,2}", flags=re.ASCII)


def select_columns(archive, member, names):
    """Stream specified columns without persisting the original rows."""
    with archive.open(member) as data, io.TextIOWrapper(data, encoding="utf-8-sig", errors="replace", newline="") as source:
        # FAA records are one line each, so a bad record cannot consume later records.
        header = [name.strip() for name in next(csv.reader([next(source)]))]
        indexes = [header.index(name) for name in names]
        for line in source:
            try:
                values = next(csv.reader([line], strict=True))
            except csv.Error:
                continue
            if len(values) == len(header):
                yield tuple(values[index].strip() for index in indexes)


def meaningful(value):
    if not value or value.upper() in {"UNKNOWN", "NONE", "N/A"}:
        return None
    return value


def load_rows(archive):
    members = {Path(name).name.upper(): name for name in archive.namelist()}
    master = [members["MASTER.TXT"]] if "MASTER.TXT" in members else [
        members[f"MASTER-{digit}.TXT"] for digit in range(1, 10)
    ]
    model_by_code = {}
    for code, manufacturer, model in select_columns(archive, members["ACFTREF.TXT"], REFERENCE_FIELDS):
        if code:
            model_by_code[code] = meaningful(manufacturer), meaningful(model)

    registrations = {}
    ambiguous = set()
    for member in master:
        for number, hex_code, octal_code, status, model_code, year_text in select_columns(archive, member, MASTER_FIELDS):
            # V and T are both explicitly described as valid registrations by the FAA.
            if status not in {"V", "T"} or N_NUMBER.fullmatch(number) is None:
                continue
            tail_number = number if number.startswith("N") else f"N{number}"
            if len(tail_number) > 6 or re.fullmatch(r"[0-9A-Fa-f]{6}", hex_code) is None:
                continue
            address = int(hex_code, 16)
            if not 0 < address < 0xFFFFFF:
                continue
            if octal_code:
                try:
                    if int(octal_code, 8) != address:
                        continue
                except ValueError:
                    continue
            year = int(year_text) if re.fullmatch(r"(18|19|20)[0-9]{2}", year_text) else None
            make_model = model_by_code.get(model_code, (None, None))
            record = tail_number, make_model, year
            if address in registrations and registrations[address] != record:
                ambiguous.add(address)
            registrations[address] = record

    return {address: value for address, value in registrations.items() if address not in ambiguous}


def build(source, destination, snapshot):
    with zipfile.ZipFile(source) as archive:
        registrations = load_rows(archive)
    if not registrations:
        raise ValueError("No valid registrations were found in the source.")

    distinct_models = {value[1] for value in registrations.values()} - {(None, None)}
    models = sorted(distinct_models, key=lambda pair: (pair[0] or "", pair[1] or ""))
    model_ids = {model: index for index, model in enumerate(models, start=1)}

    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(prefix=".aircraft-", suffix=".sqlite", dir=destination.parent, delete=False) as temp:
        temporary_path = Path(temp.name)
    try:
        database = sqlite3.connect(temporary_path)
        try:
            database.executescript("""
                CREATE TABLE models (
                    id INTEGER PRIMARY KEY,
                    manufacturer TEXT,
                    model TEXT
                );
                CREATE TABLE aircraft (
                    address INTEGER PRIMARY KEY,
                    tail_number TEXT NOT NULL,
                    model_id INTEGER REFERENCES models(id),
                    year INTEGER
                );
                CREATE TABLE metadata (
                    key TEXT PRIMARY KEY,
                    value TEXT NOT NULL
                ) WITHOUT ROWID;
            """)
            with database:
                database.executemany("INSERT INTO models VALUES (?, ?, ?)",
                                     ((index, *model) for index, model in enumerate(models, start=1)))
                database.executemany(
                    "INSERT INTO aircraft VALUES (?, ?, ?, ?)",
                    ((address, number, model_ids.get(make_model), year)
                     for address, (number, make_model, year) in sorted(registrations.items())),
                )
                database.executemany("INSERT INTO metadata VALUES (?, ?)",
                                     (("source", FAA_SOURCE), ("snapshot", snapshot)))
            database.execute("VACUUM")
            if database.execute("PRAGMA integrity_check").fetchone() != ("ok",):
                raise ValueError("The aircraft database failed its integrity check.")
            if database.execute("PRAGMA foreign_key_check").fetchone() is not None:
                raise ValueError("The aircraft database contains an invalid model reference.")
        finally:
            database.close()
        temporary_path.chmod(0o644)
        temporary_path.replace(destination)
    finally:
        temporary_path.unlink(missing_ok=True)

    print(f"{len(registrations):,} registrations, {len(models):,} model entries, {destination.stat().st_size:,} bytes")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("database", type=Path)
    parser.add_argument("--snapshot", required=True, help="Date or timestamp of the source snapshot")
    arguments = parser.parse_args()
    build(arguments.archive, arguments.database, arguments.snapshot)
