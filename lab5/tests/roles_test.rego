# Модульные тесты политик: opa test policies -v
# Группы действий здесь — фрагмент встроенных групп OpenSearch,
# data streams — ответ GET _data_stream с одним потоком logs.
package roles_test

import data.roles.cluster_admin
import data.roles.reader
import data.roles.report
import data.roles.writer

action_groups := {
	"read": {"allowed_actions": ["indices:data/read*", "indices:admin/mappings/fields/get*", "indices:admin/resolve/index"]},
	"write": {"allowed_actions": ["indices:data/write*", "indices:admin/mapping/put"]},
	"crud": {"allowed_actions": ["read", "write"]},
	"cluster_monitor": {"allowed_actions": ["cluster:monitor/*"]},
	"cluster_all": {"allowed_actions": ["cluster:*"]},
	"cluster_composite_ops_ro": {"allowed_actions": ["indices:data/read/mget", "indices:data/read/msearch", "indices:admin/aliases/get*", "indices:admin/resolve/index"]},
	"cluster_composite_ops": {"allowed_actions": ["indices:data/write/bulk", "indices:admin/aliases*", "cluster_composite_ops_ro"]},
}

opensearch_data := {
	"action_groups": action_groups,
	"data_streams": {"data_streams": [{"name": "logs"}]},
}

writer_role := {
	"cluster_permissions": ["indices:data/write/bulk"],
	"index_permissions": [{"index_patterns": ["logs"], "allowed_actions": ["indices:data/write/index", "indices:data/write/bulk*"]}],
}

reader_role := {"index_permissions": [{"index_patterns": ["logs*"], "allowed_actions": ["read"]}]}

cluster_admin_role := {"cluster_permissions": ["cluster_monitor", "cluster:admin/settings/update"]}

# --- writer ---

test_writer_ok if {
	writer.allow with input.role as writer_role with data.opensearch as opensearch_data
}

test_writer_read_denied if {
	role := json.patch(writer_role, [{"op": "add", "path": "/index_permissions/0/allowed_actions/-", "value": "read"}])
	writer.deny["индексное право \"indices:data/read*\" даёт чтение данных"] with input.role as role
		with data.opensearch as opensearch_data
}

test_writer_cluster_management_denied if {
	role := json.patch(writer_role, [{"op": "add", "path": "/cluster_permissions/-", "value": "cluster_all"}])
	writer.deny["кластерное право \"cluster:*\" даёт права на уровне кластера"] with input.role as role
		with data.opensearch as opensearch_data
}

test_writer_other_index_denied if {
	role := json.patch(writer_role, [{"op": "replace", "path": "/index_permissions/0/index_patterns", "value": ["logs*"]}])
	not writer.allow with input.role as role with data.opensearch as opensearch_data
}

test_writer_mapping_put_denied if {
	role := json.patch(writer_role, [{"op": "replace", "path": "/index_permissions/0/allowed_actions", "value": ["write"]}])
	writer.deny["индексное право \"indices:admin/mapping/put\" не относится к записи"] with input.role as role
		with data.opensearch as opensearch_data
}

test_writer_without_write_denied if {
	writer.deny["роль не даёт права записи в data stream logs"] with input.role as {"index_permissions": []}
		with data.opensearch as opensearch_data
}

test_unknown_group_denied if {
	writer.deny["неизвестная группа действий \"superuser\""] with input.role as {"cluster_permissions": ["superuser"]}
		with data.opensearch as opensearch_data
}

test_writer_not_data_stream_denied if {
	no_streams := object.union(opensearch_data, {"data_streams": {"data_streams": []}})
	writer.deny["\"logs\" не является data stream в OpenSearch"] with input.role as writer_role
		with data.opensearch as no_streams
}

# --- reader ---

test_reader_ok if {
	reader.allow with input.role as reader_role with data.opensearch as opensearch_data
}

test_reader_crud_denied if {
	role := {"index_permissions": [{"index_patterns": ["logs*"], "allowed_actions": ["crud"]}]}
	reader.deny["индексное право \"indices:data/write*\" даёт запись"] with input.role as role
		with data.opensearch as opensearch_data
}

test_reader_wide_pattern_denied if {
	role := {"index_permissions": [{"index_patterns": ["*"], "allowed_actions": ["read"]}]}
	reader.deny["шаблон индексов \"*\" выходит за пределы logs*"] with input.role as role
		with data.opensearch as opensearch_data
}

test_reader_cluster_monitor_denied if {
	role := json.patch(reader_role, [{"op": "add", "path": "/cluster_permissions", "value": ["cluster_monitor"]}])
	reader.deny["кластерное право \"cluster:monitor/*\" даёт права на уровне кластера"] with input.role as role
		with data.opensearch as opensearch_data
}

test_reader_composite_ro_allowed if {
	role := json.patch(reader_role, [{"op": "add", "path": "/cluster_permissions", "value": ["cluster_composite_ops_ro"]}])
	reader.allow with input.role as role with data.opensearch as opensearch_data
}

test_reader_composite_ops_denied if {
	role := json.patch(reader_role, [{"op": "add", "path": "/cluster_permissions", "value": ["cluster_composite_ops"]}])
	reader.deny["кластерное право \"indices:data/write/bulk\" даёт запись"] with input.role as role
		with data.opensearch as opensearch_data
}

test_reader_tenant_permissions_denied if {
	role := object.union(reader_role, {"tenant_permissions": [{"tenant_patterns": ["global_tenant"], "allowed_actions": ["kibana_all_write"]}]})
	reader.deny["права на тенанты Dashboards [\"global_tenant\"] этой роли не нужны"] with input.role as role
		with data.opensearch as opensearch_data
}

# --- cluster_admin ---

test_cluster_admin_ok if {
	cluster_admin.allow with input.role as cluster_admin_role with data.opensearch as opensearch_data
}

test_cluster_admin_composite_ops_denied if {
	role := json.patch(cluster_admin_role, [{"op": "add", "path": "/cluster_permissions/-", "value": "cluster_composite_ops"}])
	cluster_admin.deny["кластерное право \"indices:data/read/mget\" даёт доступ к данным индексов"] with input.role as role
		with data.opensearch as opensearch_data
}

test_cluster_admin_index_data_denied if {
	role := object.union(cluster_admin_role, {"index_permissions": [{"index_patterns": ["*"], "allowed_actions": ["indices:*"]}]})
	cluster_admin.deny["индексное право \"indices:*\" даёт доступ к данным индексов"] with input.role as role
		with data.opensearch as opensearch_data
}

test_cluster_admin_needs_settings if {
	cluster_admin.deny["роль не позволяет менять настройки кластера (cluster:admin/settings/update)"] with input.role as {"cluster_permissions": ["cluster_monitor"]}
		with data.opensearch as opensearch_data
}

test_cluster_admin_index_delete_denied if {
	role := object.union(cluster_admin_role, {"index_permissions": [{"index_patterns": ["*"], "allowed_actions": ["indices:admin/delete"]}]})
	cluster_admin.deny["индексное право \"indices:admin/delete\" не нужно: на индексы разрешён только просмотр состояния (indices:monitor/*)"] with input.role as role
		with data.opensearch as opensearch_data
}

test_cluster_admin_index_monitor_allowed if {
	role := object.union(cluster_admin_role, {"index_permissions": [{"index_patterns": ["*"], "allowed_actions": ["indices:monitor/stats"]}]})
	cluster_admin.allow with input.role as role with data.opensearch as opensearch_data
}

# --- report по ролям из OpenSearch ---

test_report_all_ok if {
	report.allow with data.opensearch as object.union(opensearch_data, {"roles": {"logs_writer": writer_role, "logs_reader": reader_role, "cluster_admin": cluster_admin_role}})
}

test_report_missing_role if {
	r := report.roles with data.opensearch as object.union(opensearch_data, {"roles": {"logs_writer": writer_role, "logs_reader": reader_role}})
	r.cluster_admin.violations == {"роль не найдена в OpenSearch"}
	r.logs_writer.allow
}
