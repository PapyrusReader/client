import json
import subprocess
import tempfile
import unittest
from pathlib import Path

from tools.render import ALERTS

ROOT = Path(__file__).resolve().parents[1]


class HttpErrorTests(unittest.TestCase):
    def test_http_error_threshold(self):
        host = 'papyrus-reader.com'
        labels = f'job="services",handler="subroute",host="{host}"'
        metric = 'caddy_http_request_duration_seconds_count'
        series = [
            {'series': metric + '{' + labels + ',code="200"}', 'values': '0+8x60'},
            {'series': metric + '{' + labels + ',code="500"}', 'values': '0+2x60'},
            {'series': metric + '{job="services",handler="reverse_proxy",host="papyrus-reader.com",code="200"}', 'values': '0+100x60'},
            {'series': metric + '{job="services",handler="subroute",host="monitor.papyrus-reader.com",code="200"}', 'values': '0+100x60'},
            {'series': metric + '{job="services",handler="metrics",host="proxy:9180",code="200"}', 'values': '0+100x60'},
            {'series': metric + '{job="services",handler="static_response",host="papyrus-reader.com",code="308"}', 'values': '0+100x60'},
        ]
        cases = []
        alert = next(rule[2] for rule in ALERTS if rule[0] == 'http-errors')
        cases.append({'expr': alert, 'eval_time': '10m', 'exp_samples': [{'labels': '{host="papyrus-reader.com"}', 'value': 120}]})
        fixture = {'evaluation_interval': '10s', 'tests': [{'interval': '10s', 'input_series': series, 'promql_expr_test': cases},
            {'interval': '10s', 'input_series': series[:1], 'promql_expr_test': [
                {'expr': alert, 'eval_time': '10m', 'exp_samples': []},
            ]}]}
        image = json.loads((ROOT / 'images.lock.json').read_text())['prometheus']
        with tempfile.TemporaryDirectory() as directory:
            Path(directory).chmod(0o755)
            (Path(directory) / 'traffic.yml').write_text(json.dumps(fixture))
            subprocess.run(['docker', 'run', '--rm', '-v', directory + ':/tests:ro', '--entrypoint', '/bin/promtool', image, 'test', 'rules', '/tests/traffic.yml'], check=True)
