"""The SNMP client of the lab (plan section 7.2).

It shows whether the lab works without the SNMP library of MIRA: Start-MiraLab.ps1 polls the
endpoints with it, and the tests check which credentials each device accepts.

It reads one JSON object from standard input, so that no credential shows in the process list:

    {
      "port": 1161,
      "timeoutSeconds": 1,
      "requests": [
        {"id": "a", "address": "198.18.1.1", "credential": {...}, "get": "1.3.6.1.2.1.1.5.0"},
        {"id": "b", "address": "198.18.1.1", "credential": {...}, "walk": "1.3.6.1.2.1.1"}
      ]
    }

A credential has the keys of lab/credentials.psd1. "get" reads one object and "walk" a subtree, with
bulk requests of 25 records. The requests run at the same time, each without retries.

It writes one JSON object to standard output, with a result by id:

    status      answer, timeout (no answer), or error (the device or pysnmp refused the request)
    message     what went wrong, or an empty text
    varbinds    a list of [OID, value] pairs, for a walk also those before the failure

It sends only to the lab range, and only reads.
"""

import asyncio
import ipaddress
import json
import sys

from pysnmp.hlapi.v3arch.asyncio import (
    CommunityData,
    ContextData,
    ObjectIdentity,
    ObjectType,
    SnmpEngine,
    UdpTransportTarget,
    UsmUserData,
    bulk_cmd,
    get_cmd,
    usmAesCfb128Protocol,
    usmHMAC192SHA256AuthProtocol,
)
from pysnmp.proto import errind, rfc1905

LAB_RANGE = ipaddress.ip_network("198.18.0.0/15")
MAX_REPETITIONS = 25
# The protocols of lab/credentials.psd1. Another one fails with a KeyError that names it.
AUTH_PROTOCOLS = {"SHA256": usmHMAC192SHA256AuthProtocol}
PRIVACY_PROTOCOLS = {"AES128": usmAesCfb128Protocol}


def make_auth(credential):
    """Return the pysnmp credential for one entry of lab/credentials.psd1."""
    if "Community" in credential:
        return CommunityData(credential["Community"], mpModel=1)
    return UsmUserData(
        credential["UserName"],
        authKey=credential["AuthPassword"],
        privKey=credential["PrivacyPassword"],
        authProtocol=AUTH_PROTOCOLS[credential["AuthProtocol"]],
        privProtocol=PRIVACY_PROTOCOLS[credential["PrivacyProtocol"]],
    )


def find_failure(indication, error_status):
    """Return (status, message) of a failed request, or None when it has an answer."""
    if isinstance(indication, errind.RequestTimedOut):
        return "timeout", str(indication)
    if indication:
        return "error", str(indication)
    if error_status:
        return "error", error_status.prettyPrint()
    return None


async def run_get(call, oid):
    """Read one object."""
    indication, error_status, _, varbinds = await get_cmd(
        *call, ObjectType(ObjectIdentity(oid)), lookupMib=False
    )
    failure = find_failure(indication, error_status)
    if failure:
        return (*failure, [])
    name, value = varbinds[0]
    if isinstance(value, (rfc1905.NoSuchObject, rfc1905.NoSuchInstance)):
        return "error", f"the device has no {name}", []
    return "answer", "", [[str(name), value.prettyPrint()]]


async def run_walk(call, root):
    """Read a subtree, and stop at the first record after it."""
    found = []
    last = root
    while True:
        indication, error_status, _, varbinds = await bulk_cmd(
            *call,
            0,
            MAX_REPETITIONS,
            ObjectType(ObjectIdentity(last)),
            lookupMib=False,
        )
        failure = find_failure(indication, error_status)
        if failure:
            return (*failure, found)
        if not varbinds:
            return "error", "an answer without records", found
        for name, value in varbinds:
            oid = str(name)
            if isinstance(value, rfc1905.EndOfMibView) or not oid.startswith(root + "."):
                return "answer", "", found
            # Otherwise a device that repeats an OID would keep the walk going forever.
            if [int(part) for part in oid.split(".")] <= [int(part) for part in last.split(".")]:
                return "error", f"{oid} does not come after {last}", found
            found.append([oid, value.prettyPrint()])
            last = oid


async def run_request(request, engine, port, timeout):
    """Run one request and return its result."""
    target = await UdpTransportTarget.create(
        (request["address"], port), timeout=timeout, retries=0
    )
    call = (engine, make_auth(request["credential"]), target, ContextData())
    if "walk" in request:
        status, message, varbinds = await run_walk(call, request["walk"])
    else:
        status, message, varbinds = await run_get(call, request["get"])
    return {"status": status, "message": message, "varbinds": varbinds}


async def main():
    """Run every request of standard input."""
    work = json.load(sys.stdin)
    requests = work["requests"]
    # Checked for all of them before the first one is sent.
    for request in requests:
        if ipaddress.ip_address(request["address"]) not in LAB_RANGE:
            sys.exit(f"{request['address']} is outside the lab range {LAB_RANGE}.")

    # One engine per credential: an engine keeps one password for each user name. Making one takes 0.3 s.
    keys = [json.dumps(request["credential"], sort_keys=True) for request in requests]
    engines = {key: SnmpEngine() for key in set(keys)}
    results = await asyncio.gather(
        *(
            run_request(request, engines[key], work["port"], work["timeoutSeconds"])
            for request, key in zip(requests, keys, strict=True)
        )
    )
    json.dump(
        {request["id"]: result for request, result in zip(requests, results, strict=True)},
        sys.stdout,
    )


if __name__ == "__main__":
    asyncio.run(main())
