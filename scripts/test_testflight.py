"""Offline regression checks for the embedded TestFlight association workflow."""
import io
import json
from pathlib import Path
import sys
import types
import unittest
from unittest.mock import patch


class TestFlightAssociationTests(unittest.TestCase):
    def run_workflow(self, already_attached):
        source = Path(__file__).with_name('testflight.sh').read_text().split("<<'PY'\n", 1)[1].rsplit('\nPY', 1)[0]
        posts = []

        class Response(io.BytesIO):
            status = 200

        def request(req):
            url = req.full_url
            if req.method == 'POST':
                posts.append(url)
                if len(posts) == 1:
                    from urllib.error import HTTPError
                    raise HTTPError(url, 409, 'conflict', {}, io.BytesIO(b'{}'))
                return Response(b'{}')
            if '/relationships/builds?' in url:
                return Response(json.dumps({'data': [{'id': 'build'}] if already_attached else []}).encode())
            if 'include=buildBetaDetail' in url:
                return Response(b'{"included":[{"type":"buildBetaDetails","attributes":{"internalBuildState":"IN_BETA_TESTING"}}]}')
            return Response(b'{"data":[{"id":"build","attributes":{"processingState":"VALID"}}]}')

        jwt = types.SimpleNamespace(encode=lambda *args, **kwargs: 'fake-token')
        with patch.dict(sys.modules, jwt=jwt), patch.object(sys, 'argv', ['script', 'key', 'issuer', '/fake/key', 'app', 'version', 'group']), \
                patch.object(Path, 'read_text', return_value='fake-key'), patch('urllib.request.urlopen', side_effect=request), \
                patch('time.sleep'), patch('builtins.print'):
            exec(compile(source, 'testflight-embedded', 'exec'), {})
        return len(posts)

    def test_conflict_without_membership_retries_attachment(self):
        self.assertEqual(self.run_workflow(False), 2)

    def test_conflict_with_confirmed_membership_is_idempotent(self):
        self.assertEqual(self.run_workflow(True), 1)


if __name__ == '__main__':
    unittest.main()
