#!/usr/bin/env python3
# Runs the real egress program (runtime/provider/egress, its own code unchanged) with only name
# resolution stood in for, so the tests control the answers a name gets (EgressTest):
#
#   egress-dns.py ANSWERS CALLS EGRESS ARGUMENT...
#
# ANSWERS is a JSON object: each name to a list of answers, one per resolution (the last one
# repeats), each a list of addresses. Every resolution is recorded in CALLS ("NAME\n"). A name
# not listed does not resolve.
import json
import runpy
import socket
import sys

answers_file, calls_file, egress = sys.argv[1:4]
with open(answers_file) as f:
    answers = json.load(f)
asked = {}


def getaddrinfo(host, port, family=0, type=0, proto=0, flags=0):
    with open(calls_file, "a") as f:
        f.write(host + "\n")
    if host not in answers:
        raise socket.gaierror(socket.EAI_NONAME, "Name or service not known")
    n = asked.get(host, 0)
    asked[host] = n + 1
    given = answers[host][min(n, len(answers[host]) - 1)]
    out = []
    for address in given:
        if ":" in address:
            out.append((socket.AF_INET6, socket.SOCK_STREAM, socket.IPPROTO_TCP, "", (address, int(port), 0, 0)))
        else:
            out.append((socket.AF_INET, socket.SOCK_STREAM, socket.IPPROTO_TCP, "", (address, int(port))))
    return out


socket.getaddrinfo = getaddrinfo
sys.argv = [egress] + sys.argv[4:]
runpy.run_path(egress, run_name="__main__")
