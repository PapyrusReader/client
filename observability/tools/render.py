#!/usr/bin/env python3
"""Generate reviewable Grafana JSON from the dashboard and alert definitions."""
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def container_usage(expression):
 return 'label_replace(max by(id) (' + expression + '), "container_id", "$1", "id", ".*docker[-/]([a-f0-9]{64})([.]scope)?") * on(container_id) group_left(project,service) max by(container_id,project,service) (papyrus_container_info)'


RESOURCE_PANELS = [
    ('Host CPU utilization', '1 - avg(rate(node_cpu_seconds_total{mode="idle"}[5m]))', 'percentunit', 'Host CPU utilization'),
    ('Available memory', 'node_memory_MemAvailable_bytes', 'bytes', 'Available memory'),
    ('Root filesystem available', 'papyrus_root_available_bytes', 'bytes', 'Root filesystem available'),
    ('Storage growth', 'papyrus_storage_bytes', 'bytes', '{{kind}}'),
    ('Container CPU cores', container_usage('rate(container_cpu_usage_seconds_total{image!=""}[5m])'), 'short', '{{service}}'),
    ('Container memory working set', container_usage('container_memory_working_set_bytes{image!=""}'), 'bytes', '{{service}}'),
    ('Network received', 'rate(papyrus_host_network_receive_bytes_total[5m])', 'Bps', 'Network received'),
    ('Network sent', 'rate(papyrus_host_network_transmit_bytes_total[5m])', 'Bps', 'Network sent'),
    ('Public probes', 'last_over_time(probe_success[6m])', 'short', '{{job}}'),
    ('Required services', 'papyrus_container_healthy', 'short', '{{service}}'),
]


def resources_dashboard():
    panels = []
    for index, (title, expr, unit, legend) in enumerate(RESOURCE_PANELS):
        panels.append({
            'id': index + 1,
            'title': title,
            'type': 'timeseries',
            'datasource': {'type': 'prometheus', 'uid': 'prometheus'},
            'targets': [{'refId': 'A', 'expr': expr, 'legendFormat': legend}],
            'gridPos': {'x': (index % 2) * 12, 'y': (index // 2) * 8, 'w': 12, 'h': 8},
            'fieldConfig': {'defaults': {'unit': unit}, 'overrides': []},
        })

    return {
        'uid': 'papyrus-resources', 'title': 'Papyrus / Resources', 'schemaVersion': 39,
        'version': 1, 'editable': False, 'timezone': 'browser', 'refresh': '30s',
        'time': {'from': 'now-6h', 'to': 'now'}, 'tags': ['Papyrus'], 'panels': panels,
        'description': 'Host and container utilization. Service health and public probes show 1 when healthy and 0 during failures.',
    }


def unless_loki_paused(metric, selector):
    # Match the stopped Loki series only. Keep other failures and missing guard data visible.
    return f'({metric} < 1) unless ({metric}{{{selector}}} and on() (papyrus_loki_disk_guard_active == 1))'


ALERTS = [
 ('probe-failed','Public service probe failed','min(probe_success{instance="prometheus.exporter.blackbox.public"}) < 1','3m','critical'),
 ('web-probe-failed','Website or web app probe failed','last_over_time(probe_success{instance="prometheus.exporter.blackbox.web"}[6m]) < 1','6m','critical'),
 ('vpn-unavailable','Monitoring VPN or private DNS unavailable','min(papyrus_vpn_service_up) < 1','3m','critical'),
 ('container-unhealthy','Required container unhealthy',unless_loki_paused('papyrus_container_healthy', 'service="loki"'),'3m','critical'),
 ('collection-down','Metrics scrape failed',unless_loki_paused('up', 'instance="loki:3100"'),'3m','critical'),
 ('host-collector-stale','Host collector stale','time() - papyrus_host_collector_timestamp_seconds > 180','1m','critical'),
 ('app-statistics-stale','App statistics collection stale','time() - papyrus_app_statistics_timestamp_seconds > 900','1m','warning'),
 ('memory-low','Available host memory below 15%','node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes < 0.15','10m','warning'),
 ('memory-critical','Available host memory below 8%','node_memory_MemAvailable_bytes / node_memory_MemTotal_bytes < 0.08','5m','critical'),
 ('cpu-high','Sustained high CPU','1 - avg(rate(node_cpu_seconds_total{mode="idle"}[5m])) > 0.85','15m','warning'),
 ('disk-low','Root disk below 12 GiB','papyrus_root_available_bytes < 12884901888','5m','warning'),
 ('disk-critical','Root disk below 8 GiB','papyrus_root_available_bytes < 8589934592','1m','critical'),
 ('disk-forecast','Root disk projected full within 7 days','predict_linear(papyrus_root_available_bytes[3d], 604800) < 0','2h','warning'),
 ('restarts','Repeated container restarts','increase(papyrus_container_restarts_total[15m]) >= 3','1m','warning'),
 ('oom','Container OOM detected','increase(papyrus_container_oom_total[10m]) > 0','0s','critical'),
 ('http-errors','Elevated HTTP server errors','(sum by(host) (increase(caddy_http_request_duration_seconds_count{handler="subroute",code=~"5.."}[10m])) >= 20) and (sum by(host) (rate(caddy_http_request_duration_seconds_count{handler="subroute",code=~"5.."}[10m])) / sum by(host) (rate(caddy_http_request_duration_seconds_count{handler="subroute"}[10m])) > 0.05)','5m','critical'),
 ('db-unreachable','Database monitoring connection failed','pg_up < 1','3m','critical'),
 ('replication-inactive','Logical replication slot inactive','papyrus_replication_active < 1','5m','warning'),
 ('db-connections','Database connections above 80%','sum by(instance) (pg_stat_database_numbackends) / on(instance) pg_settings_max_connections > 0.8','10m','warning'),
 ('wal-retained','Replication retaining over 512 MiB WAL','papyrus_replication_retained_wal_bytes > 536870912','10m','warning'),
 ('tls-expiry','TLS certificate expires within 14 days','last_over_time(probe_ssl_earliest_cert_expiry[6m]) - time() < 1209600','10m','warning'),
 ('loki-paused','Loki paused by disk guard','papyrus_loki_disk_guard_active > 0','0s','critical'),
]


def app_statistics_dashboard():
 panels = []

 def panel(title, expression, unit, x, y, width=12, height=8, kind='timeseries', legend='', description=''):
  result = {'id': len(panels)+1, 'title': title, 'type': kind,
            'description': description, 'datasource': {'type': 'prometheus', 'uid': 'prometheus'},
            'targets': [{'refId': 'A', 'expr': expression, 'legendFormat': legend, 'instant': kind == 'stat', 'range': kind != 'stat'}],
            'gridPos': {'x': x, 'y': y, 'w': width, 'h': height},
            'fieldConfig': {'defaults': {'unit': unit, 'min': 0}, 'overrides': []}}
  if kind == 'stat':
   result['fieldConfig']['defaults']['color'] = {'mode': 'fixed', 'fixedColor': 'blue'}
   result['options'] = {'reduceOptions': {'calcs': ['lastNotNull'], 'fields': '', 'values': False},
                        'colorMode': 'value', 'graphMode': 'none'}
  panels.append(result)
  return result

 panel('Registered users', 'sum(papyrus_app_users)', 'short', 0, 0, 6, 4, 'stat',
       description='Current accounts, including disabled accounts. Deleted accounts are excluded.')
 panel('Library entries', 'sum(papyrus_app_books)', 'short', 6, 0, 6, 4, 'stat',
       description='Synced book records, including physical and metadata-only books. Copies in different libraries count separately.')
 panel('Uploaded files', 'sum(papyrus_app_files)', 'short', 12, 0, 6, 4, 'stat',
       description='Registered book files and covers. Device-only files are excluded.')
 panel('Uploaded file bytes', 'sum(papyrus_app_file_bytes)', 'bytes', 18, 0, 6, 4, 'stat',
       description='Logical sizes of registered uploads, including duplicate copies. Not filesystem disk usage.')
 panel('Distinct uploaded book contents', 'papyrus_app_distinct_uploaded_contents', 'short', 0, 4, 8, 4, 'stat',
       description='Distinct valid SHA-256 checksums among uploaded book files. Different formats or editions can count separately. This is not a count of literary works.')
 age = panel('Statistics age', 'time() - papyrus_app_statistics_timestamp_seconds', 's', 8, 4, 8, 4, 'stat',
             description='Time since the last successful collection. Normally under five minutes. Last good values remain visible if collection fails.')
 age['fieldConfig']['defaults']['thresholds'] = {'mode': 'absolute', 'steps': [
     {'color': 'green', 'value': None}, {'color': 'orange', 'value': 600}, {'color': 'red', 'value': 900}]}
 age['fieldConfig']['defaults']['color'] = {'mode': 'thresholds'}
 health = panel('Latest collection', 'papyrus_app_collection_success', 'short', 16, 4, 8, 4, 'stat')
 health['fieldConfig']['defaults']['mappings'] = [{'type': 'value', 'options': {
     '0': {'text': 'Failed', 'color': 'red'}, '1': {'text': 'Successful', 'color': 'green'}}}]
 panel('Registered users over time', 'sum(papyrus_app_users)', 'short', 0, 8, legend='Accounts')
 panel('Recent registrations', 'papyrus_app_recent_registrations', 'short', 12, 8, legend='Last {{window}}',
       description='Accounts created in each trailing window that still exist.')
 panel('Library entries over time', 'sum(papyrus_app_books)', 'short', 0, 16, legend='Library entries')
 storage = panel('Upload storage', 'sum(papyrus_app_file_bytes)', 'bytes', 12, 16, legend='Registered file bytes',
                 description='Media disk usage includes filesystem allocation, in-flight uploads and unregistered files.')
 storage['targets'].append({'refId': 'B', 'expr': 'papyrus_storage_bytes{kind="media"}', 'legendFormat': 'Media disk usage', 'instant': False, 'range': True})
 return {'uid': 'papyrus-app-statistics', 'title': 'Papyrus / App statistics', 'schemaVersion': 39,
         'version': 1, 'editable': False, 'timezone': 'browser', 'refresh': '5m',
         'time': {'from': 'now-6h', 'to': 'now'}, 'tags': ['Papyrus'], 'panels': panels,
         'description': 'Server-synced data, collected every five minutes. Device-only data is excluded. Trends begin when collection is enabled. Only aggregate counts and bytes are retained.'}


def render():
 (ROOT/'monitoring/grafana/dashboards/resources.json').write_text(json.dumps(resources_dashboard(),indent=2)+'\n')
 (ROOT/'monitoring/grafana/dashboards/app-statistics.json').write_text(json.dumps(app_statistics_dashboard(),indent=2)+'\n')
 rules=[]
 for uid,title,expr,pending,severity in ALERTS:
  if uid != 'http-errors':
   expr = re.sub(r' (>=|>|<) ', r' \1 bool ', expr)
  rules.append({'uid':'papyrus-'+uid,'title':title,'condition':'C','for':pending,'noDataState':'OK' if uid in ['http-errors','wal-retained','replication-inactive','oom','restarts'] else 'Alerting','execErrState':'Alerting','annotations':{'summary':title,'description':'Inspect the Papyrus dashboards and the observability recovery runbook.'},'labels':{'severity':severity},'data':[{'refId':'A','relativeTimeRange':{'from':600,'to':0},'datasourceUid':'prometheus','model':{'refId':'A','expr':expr,'instant':True,'intervalMs':1000,'maxDataPoints':43200}},{'refId':'C','datasourceUid':'__expr__','model':{'refId':'C','type':'threshold','expression':'A','conditions':[{'evaluator':{'type':'gt','params':[0]},'operator':{'type':'and'},'reducer':{'type':'last'},'type':'query','query':{'params':['C']}}]}}]})
 (ROOT/'monitoring/grafana/provisioning/alerting/rules.yml').write_text(json.dumps({'apiVersion':1,'groups':[{'orgId':1,'name':'Papyrus production','folder':'Papyrus','interval':'1m','rules':rules}]},indent=2)+'\n')


if __name__ == '__main__':
 render()
