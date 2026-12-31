import json
import subprocess
import tempfile
import unittest
from pathlib import Path
from tools.render import container_usage

ROOT = Path(__file__).resolve().parents[1]


def probe_alert_fixture(rules):
    # The API recovers while the failed web check waits for its next five-minute sample.
    web = 'instance="prometheus.exporter.blackbox.web",job="integrations/blackbox/website"'
    api = 'instance="prometheus.exporter.blackbox.public",job="integrations/blackbox/api"'
    return {
        'interval': '1m',
        'input_series': [
            {'series': 'probe_success{' + web + '}', 'values': '1 _ _ _ _ 0 _ _ _ _ 1'},
            {'series': 'probe_success{' + api + '}', 'values': '1 0 0 0 0 1 1 1 1 1 1'},
        ],
        'promql_expr_test': [
            {'expr': rules['papyrus-' + rule], 'eval_time': f'{minute}m',
             'exp_samples': [{'labels': labels, 'value': expected}]}
            for minute, api_failed, web_failed in [(4, 1, 0), (5, 0, 1), (9, 0, 1), (10, 0, 0)]
            for rule, labels, expected in [('probe-failed', '{}', api_failed),
                                           ('web-probe-failed', '{' + web + '}', web_failed)]
        ],
    }


class AlertExpressionTests(unittest.TestCase):
    def test_memory_and_container_alerts_clear_and_fire(self):
        document = json.loads((ROOT / 'monitoring/grafana/provisioning/alerting/rules.yml').read_text())
        rules = {rule['uid']: rule['data'][0]['model']['expr'] for rule in document['groups'][0]['rules']}
        cases = []
        for minute, expected in [(0, 0), (1, 1), (2, 0)]:
            cases += [
                {'expr': rules['papyrus-memory-low'], 'eval_time': f'{minute}m', 'exp_samples': [{'labels': '{}', 'value': expected}]},
                {'expr': rules['papyrus-container-unhealthy'], 'eval_time': f'{minute}m', 'exp_samples': [{'labels': '{project="papyrus-production",service="api"}', 'value': expected}]},
                {'expr': rules['papyrus-db-connections'], 'eval_time': f'{minute}m', 'exp_samples': [{'labels': '{instance="postgresql://database:5432/papyrus"}', 'value': expected}]},
            ]
        fixture = {'evaluation_interval': '1m', 'tests': [{'interval': '1m', 'input_series': [
            {'series': 'node_memory_MemTotal_bytes', 'values': '1000 1000 1000'},
            {'series': 'node_memory_MemAvailable_bytes', 'values': '800 50 800'},
            {'series': 'papyrus_container_healthy{project="papyrus-production",service="api"}', 'values': '1 0 1'},
            {'series': 'pg_stat_database_numbackends{instance="postgresql://database:5432/papyrus",datname="papyrus"}', 'values': '5 90 5'},
            {'series': 'pg_settings_max_connections{instance="postgresql://database:5432/papyrus",server="database:5432"}', 'values': '100 100 100'},
        ], 'promql_expr_test': cases}]}
        fixture['tests'].append(probe_alert_fixture(rules))
        # The disk guard masks only Loki. An unrelated outage still fires.
        fixture['tests'].append({'interval': '1m', 'input_series': [
            {'series': 'papyrus_loki_disk_guard_active', 'values': '0 1 0'},
            {'series': 'papyrus_container_healthy{service="loki"}', 'values': '0 0 0'},
            {'series': 'papyrus_container_healthy{service="api"}', 'values': '0 0 0'},
            {'series': 'up{instance="loki:3100"}', 'values': '0 0 0'},
            {'series': 'up{instance="proxy:9180"}', 'values': '0 0 0'},
        ], 'promql_expr_test': [
            {'expr': rules['papyrus-' + rule], 'eval_time': f'{minute}m',
             'exp_samples': [{'labels': '{' + label + '="' + value + '"}', 'value': 1}
                             for value in ([other] if minute == 1 else [other, loki])]}
            for minute in range(3)
            for rule, label, other, loki in [('container-unhealthy', 'service', 'api', 'loki'),
                                             ('collection-down', 'instance', 'proxy:9180', 'loki:3100')]
        ]})
        fixture['tests'].append({'interval': '1h', 'input_series': [
            {'series': 'papyrus_root_available_bytes{host="burst"}', 'values': '15000000000+0x70 6000000000 15000000000'},
            {'series': 'papyrus_root_available_bytes{host="growth"}', 'values': '20000000000-100000000x72'},
        ], 'promql_expr_test': [
            {'expr': rules['papyrus-disk-forecast'], 'eval_time': '72h', 'exp_samples': [
                {'labels': '{host="burst"}', 'value': 0},
                {'labels': '{host="growth"}', 'value': 1},
            ]}
        ]})
        identifier = 'a' * 64
        fixture['tests'].append({'interval': '1m', 'input_series': [
            {'series': f'container_memory_working_set_bytes{{id="/system.slice/docker-{identifier}.scope",image="example",instance="old"}}', 'values': '100'},
            {'series': f'container_memory_working_set_bytes{{id="/system.slice/docker-{identifier}.scope",image="example",instance="new"}}', 'values': '100'},
            {'series': 'container_memory_working_set_bytes{id="/",image=""}', 'values': '1000'},
            {'series': f'papyrus_container_info{{container_id="{identifier}",project="papyrus-production",service="api"}}', 'values': '1'},
        ], 'promql_expr_test': [{'expr': container_usage('container_memory_working_set_bytes{image!=""}'), 'eval_time': '0m', 'exp_samples': [
            {'labels': f'{{id="/system.slice/docker-{identifier}.scope",container_id="{identifier}",project="papyrus-production",service="api"}}', 'value': 100},
        ]}]})
        image = json.loads((ROOT / 'images.lock.json').read_text())['prometheus']
        fixture['tests'].append({'interval': '1m', 'input_series': [
            {'series': 'papyrus_app_statistics_timestamp_seconds', 'values': '0+0x20 1260'},
        ], 'promql_expr_test': [
            {'expr': rules['papyrus-app-statistics-stale'], 'eval_time': f'{minute}m',
             'exp_samples': [{'labels': '{}', 'value': value}]}
            for minute, value in [(0, 0), (16, 1), (21, 0)]
        ]})
        with tempfile.TemporaryDirectory() as directory:
            Path(directory).chmod(0o755)
            (Path(directory) / 'alerts.yml').write_text(json.dumps(fixture))
            subprocess.run(['docker', 'run', '--rm', '-v', directory + ':/tests:ro', '--entrypoint', '/bin/promtool', image, 'test', 'rules', '/tests/alerts.yml'], check=True)
