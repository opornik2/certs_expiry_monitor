#!/usr/bin/env python2
from common.encryption.KMIPFetcher import unpack_credential
with open('/dev/stdin', 'r') as fh:
    cert = fh.read()
    username, password, client_cert, client_key = unpack_credential(cert)
    print(client_cert)
