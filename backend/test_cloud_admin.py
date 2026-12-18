import sys
import tempfile
import threading
import time
import zipfile
from base64 import b64decode
import unittest
from pathlib import Path
from subprocess import CompletedProcess
from unittest.mock import patch

from cryptography.hazmat.primitives.asymmetric import rsa
from werkzeug.test import Client

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'admin_console'))
from cloud_admin import create_cloud_app
from flutter_bridge import create_bridge, web_credentials
from license_protocol import check_binding, make_request, public_pem, verify, LicenseError


class CloudAdminTests(unittest.TestCase):
    def test_local_password_login_and_installer_download(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            data = root / 'data'
            data.mkdir()
            password = 'local-test-password'
            with (patch('flutter_bridge.sys.stdin.isatty', return_value=True),
                  patch('builtins.input', return_value='مدير'),
                  patch('flutter_bridge.getpass', side_effect=[password, password])):
                credentials = web_credentials(data)
            self.assertNotEqual(credentials[1], password)
            self.assertEqual(web_credentials(data), credentials)
            app = create_bridge(root, data, 'test-server-secret', download_exports=True,
                                credentials=credentials)
            client = app.test_client()
            export_id = 'e' * 32
            export_folder = data / 'exports' / export_id
            export_folder.mkdir(parents=True)
            content = b'MZlocal-test-installer'
            (export_folder / 'Test-Setup.exe').write_bytes(content)
            url = '/admin-api/exports/' + export_id
            self.assertEqual(client.get('/admin-api/login-mode').json,
                             {'password_login': True, 'signed_in': False})
            self.assertEqual(client.get(url).status_code, 401)
            self.assertEqual(client.get('/admin-api/customers', headers={
                'Authorization': 'Bearer test-server-secret',
            }).status_code, 401)
            self.assertEqual(client.post('/admin-api/login', json={
                'username': 'مدير', 'password': 'wrong',
            }).status_code, 401)
            login = client.post('/admin-api/login', json={'username': 'مدير', 'password': password})
            self.assertEqual(login.status_code, 200)
            self.assertIn('HttpOnly', login.headers['Set-Cookie'])
            self.assertTrue(client.get('/admin-api/login-mode').json['signed_in'])
            self.assertEqual(client.get('/admin-api/customers').status_code, 200)
            with client.head(url) as metadata:
                self.assertEqual(metadata.content_length, len(content))
            with client.get(url) as download:
                self.assertEqual(download.get_data(), content)
            with client.get(url, headers={'X-POS-Installer': 'binary'}) as download:
                self.assertEqual(download.get_data(), content)
                self.assertNotIn('Content-Disposition', download.headers)
            part = client.get(url + '?part=0')
            self.assertEqual(part.status_code, 200)
            self.assertEqual(part.json['total'], len(content))
            self.assertEqual(part.json['offset'], 0)
            self.assertEqual(b64decode(part.json['data']), content)
            self.assertEqual(client.get(url + '?part=2').status_code, 416)
            self.assertEqual(app.test_client().get(url + '?part=0').status_code, 401)
            self.assertEqual(client.post('/admin-api/logout').status_code, 415)
            self.assertEqual(client.post('/admin-api/logout', json={}).status_code, 200)
            self.assertEqual(client.get(url).status_code, 401)
            restarted = create_bridge(root, data, 'another-server-secret',
                                      credentials=web_credentials(data)).test_client()
            self.assertEqual(restarted.post('/admin-api/login', json={
                'username': 'مدير', 'password': password,
            }).status_code, 200)

    def test_export_and_online_approval_bind_the_customer_device(self):
        signer = rsa.generate_private_key(public_exponent=65537, key_size=3072)
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / 'release'
            root.mkdir()
            (root / 'VERSION.json').write_text('{"version":"1.30.0","step":53}')
            data = Path(temporary) / 'persistent'
            (root / 'index.html').write_text('<h1>POSAdmin</h1>')
            app = create_cloud_app(root, data, root, 'a' * 32, 'b' * 32,
                                   'https://activation.example.test', key_provider=lambda: signer)
            client = Client(app)
            headers = {'Authorization': 'Bearer ' + 'a' * 32}
            with client.get('/') as page:
                self.assertEqual(page.get_data(), b'<h1>POSAdmin</h1>')
            self.assertEqual(client.get('/admin-api/customers').status_code, 401)
            self.assertEqual(client.post('/v1/admin/pending', headers=headers).status_code, 405)
            created = client.post('/admin-api/customers', headers=headers, json={
                'name': 'Test', 'customer_name': 'Test customer', 'owner_name': 'Owner',
                'owner_phone': '07700000000', 'password': 'synthetic-password',
            })
            self.assertEqual(created.status_code, 201, created.json)
            identity = created.json['id']

            def build(command, **kwargs):
                destination = Path(command[command.index('--output-dir') + 1])
                destination.mkdir(parents=True)
                (destination / 'Test-Setup.exe').write_bytes(b'MZinstaller')
                return CompletedProcess(command, 0)

            with (
                patch('flutter_bridge.validate_native_release'),
                patch('flutter_bridge.application_name', return_value='Test'),
                patch('flutter_bridge.subprocess.run', side_effect=build),
            ):
                exported = client.post(f'/admin-api/customers/{identity}/export',
                                       headers=headers, json={})
            self.assertEqual(exported.status_code, 200, exported.json)
            self.assertNotIn('file', exported.json)
            url = '/admin-api/exports/' + exported.json['download_id']
            self.assertEqual(client.get(url).status_code, 401)
            with client.head(url, headers=headers) as metadata:
                self.assertEqual(metadata.status_code, 200)
                self.assertEqual(metadata.headers['Content-Length'], '11')
                self.assertEqual(metadata.get_data(), b'')
            with client.get(url, headers=headers) as download:
                self.assertEqual(download.get_data(), b'MZinstaller')
                self.assertIn('attachment', download.headers['Content-Disposition'])
            self.assertEqual(client.post(url, data={'download_token': 'incorrect'}).status_code, 401)
            ticket = client.post(url, data={'download_token': 'a' * 32})
            self.assertEqual(ticket.status_code, 303)
            self.assertEqual(ticket.location, url)
            self.assertIn('HttpOnly', ticket.headers['Set-Cookie'])
            with client.get(ticket.location) as download:
                self.assertEqual(download.get_data(), b'MZinstaller')
                self.assertIn('attachment', download.headers['Content-Disposition'])
            self.assertEqual(client.get('/admin-api/exports/' + 'e' * 32).status_code, 401)
            self.assertEqual(client.get('/admin-api/customers').status_code, 401)
            saved_file = data / 'exports' / exported.json['download_id'] / 'Test-Setup.exe'
            saved_file.write_bytes(b'')
            self.assertEqual(client.head(url, headers=headers).status_code, 409)

            building = threading.Event()
            release_build = threading.Event()

            def paused_build(command, **kwargs):
                kwargs['stdout'].write('POS_EXPORT_STEP 2\n')
                kwargs['stdout'].flush()
                building.set()
                if not release_build.wait(10):
                    raise RuntimeError('The progress test did not release the build.')
                return build(command, **kwargs)

            history_url = f'/admin-api/customers/{identity}/exports'
            with (
                patch('flutter_bridge.validate_native_release'),
                patch('flutter_bridge.application_name', return_value='Test'),
                patch('flutter_bridge.subprocess.run', side_effect=paused_build),
            ):
                try:
                    response = client.post(f'/admin-api/customers/{identity}/export',
                                           headers=headers, json={'background': True})
                    self.assertEqual(response.status_code, 202)
                    self.assertTrue(building.wait(5))
                    for _ in range(60):
                        progress = client.get(history_url, headers=headers).json['job']
                        if progress['step'] == 2:
                            break
                        time.sleep(0.05)
                    self.assertEqual((progress['status'], progress['step']), ('running', 2))
                finally:
                    release_build.set()
                for _ in range(100):
                    history = client.get(history_url, headers=headers).json
                    if history['job']['status'] == 'complete':
                        break
                    time.sleep(0.05)
                self.assertEqual(history['job']['status'], 'complete')
                new_export = history['job']['download_id']
                self.assertIn(new_export, [entry['download_id'] for entry in history['exports']])
                restarted = Client(create_cloud_app(root, data, root, 'a' * 32, 'b' * 32,
                                                    'https://activation.example.test'))
                self.assertEqual(restarted.get(history_url, headers=headers).json['exports'], history['exports'])

            def build_clients(command, **kwargs):
                if command[2] == 'linux':
                    return CompletedProcess(command, 1)
                destination = Path(command[3])
                destination.mkdir(parents=True)
                with zipfile.ZipFile(destination / 'MoonPOS-web.zip', 'w') as archive:
                    archive.writestr('index.html', '<h1>Cashier</h1>')
                return CompletedProcess(command, 0)

            export_url = f'/admin-api/customers/{identity}/export'
            with (patch('flutter_bridge.unavailable', return_value=None),
                  patch('flutter_bridge.subprocess.run', side_effect=build_clients)):
                for platforms in ([], ['web', 'web'], ['invalid'], [{'platform': 'web'}]):
                    response = client.post(export_url, headers=headers, json={'platforms': platforms})
                    self.assertEqual(response.status_code, 400)
                response = client.post(export_url, headers=headers, json={
                    'platforms': ['web'], 'server_url': 'http://invalid_name',
                })
                self.assertEqual(response.status_code, 400)
                response = client.post(export_url, headers=headers, json={
                    'platforms': ['web', 'linux'], 'server_url': 'http://192.168.1.10:5000',
                })
                self.assertEqual(response.status_code, 202, response.json)
                for _ in range(100):
                    history = client.get(history_url, headers=headers).json
                    if history['job']['status'] != 'running':
                        break
                    time.sleep(0.05)
                self.assertEqual(history['job']['status'], 'partial')
                self.assertEqual([(target['platform'], target['status']) for target in history['job']['targets']],
                                 [('web', 'complete'), ('linux', 'failed')])
                exported_web = history['job']['targets'][0]['download_id']
                with client.get('/admin-api/exports/' + exported_web, headers=headers) as response:
                    self.assertTrue(response.get_data().startswith(b'PK'))
                self.assertEqual(next(entry['platform'] for entry in history['exports']
                                      if entry['download_id'] == exported_web), 'web')

            signed = (data / 'editions' / identity / 'deployment.pos').read_text()
            deployment = verify(signed, public_pem(signer), 'deployment')
            secret = deployment['activation_relay']['secret']
            device = {'Authorization': f'Bearer {secret}'}
            code = make_request(identity, 'c' * 64)
            self.assertEqual(client.post('/v1/device', json={'request': code}).status_code, 403)
            self.assertIsNone(client.post('/v1/device', headers=device, json={'request': code}).json['token'])
            self.assertEqual(client.get('/admin-api/pending', headers=headers).json['requests'][0]['request'], code)
            self.assertEqual(client.post('/admin-api/activation', headers=headers, json={
                'request': code, 'online': True, 'customer_id': 'e' * 32,
            }).status_code, 400)
            issued = client.post('/admin-api/activation', headers=headers,
                                 json={'request': code, 'online': True, 'customer_id': identity})
            self.assertEqual(issued.status_code, 200, issued.json)
            token = client.post('/v1/device', headers=device, json={'request': code}).json['token']
            self.assertEqual(token, issued.json['token'])
            claims = verify(token, public_pem(signer), 'license')
            check_binding(claims, identity, 'c' * 64)
            with self.assertRaises(LicenseError):
                check_binding(claims, identity, 'd' * 64)
