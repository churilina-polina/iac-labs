# Роль записи: только запись в data stream logs,
# без чтения и без управления кластером.
package roles.writer

import data.roles.lib

data_stream := "logs"

write_space := "indices:data/write"

deny contains msg if {
	some g in lib.unknown_groups(lib.all_entries(input.role))
	msg := sprintf("неизвестная группа действий %q", [g])
}

deny contains msg if {
	some perm in lib.index_permissions(input.role)
	some p in perm.index_patterns
	p != data_stream
	msg := sprintf("шаблон индексов %q: запись разрешена только в data stream %q", [p, data_stream])
}

deny contains msg if {
	some a in lib.cluster_actions(input.role)
	msg := violation("кластерное", a)
}

deny contains msg if {
	some perm in lib.index_permissions(input.role)
	some a in lib.index_actions(perm)
	msg := violation("индексное", a)
}

# logs должен быть именно data stream, а не обычным индексом: проверяем по данным OpenSearch
deny contains msg if {
	not data_stream in lib.data_stream_names
	msg := sprintf("%q не является data stream в OpenSearch", [data_stream])
}

deny contains "роль не даёт права записи в data stream logs" if {
	not grants_write
}

grants_write if {
	some perm in lib.index_permissions(input.role)
	data_stream in perm.index_patterns
	some a in lib.index_actions(perm)
	lib.overlaps(a, write_space)
}

violation(scope, a) := sprintf("%s право %q даёт чтение данных", [scope, a]) if {
	lib.overlaps(a, "indices:data/read")
} else := sprintf("%s право %q даёт права на уровне кластера", [scope, a]) if {
	lib.overlaps(a, "cluster:")
} else := sprintf("%s право %q не относится к записи", [scope, a]) if {
	not lib.within(a, write_space)
}

deny contains msg if {
	some msg in lib.tenant_violations(input.role)
}

default allow := false

allow if count(deny) == 0
