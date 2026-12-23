# Роль чтения: только чтение индексов logs*.
package roles.reader

import data.roles.lib

index_prefix := "logs"

# Кроме indices:data/read* группы read и cluster_composite_ops_ro содержат запросы
# метаданных, которые тоже ничего не меняют: поля маппинга, разрешение имён
# индексов и просмотр алиасов
read_only_spaces := {
	"indices:data/read",
	"indices:admin/mappings/fields/get",
	"indices:admin/resolve/index",
	"indices:admin/aliases/get",
	"indices:admin/aliases/exists",
}

read_only(a) if {
	some space in read_only_spaces
	lib.within(a, space)
}

deny contains msg if {
	some g in lib.unknown_groups(lib.all_entries(input.role))
	msg := sprintf("неизвестная группа действий %q", [g])
}

deny contains msg if {
	some perm in lib.index_permissions(input.role)
	some p in perm.index_patterns
	not allowed_pattern(p)
	msg := sprintf("шаблон индексов %q выходит за пределы logs*", [p])
}

allowed_pattern(p) if {
	not lib.is_regex(p)
	lib.within(p, index_prefix)
}

deny contains msg if {
	some a in lib.cluster_actions(input.role)
	not read_only(a)
	msg := violation("кластерное", a)
}

deny contains msg if {
	some perm in lib.index_permissions(input.role)
	some a in lib.index_actions(perm)
	not read_only(a)
	msg := violation("индексное", a)
}

deny contains "роль не даёт права чтения индексов logs*" if {
	not grants_read
}

grants_read if {
	some perm in lib.index_permissions(input.role)
	some a in lib.index_actions(perm)
	lib.overlaps(a, "indices:data/read")
}

violation(scope, a) := sprintf("%s право %q даёт запись", [scope, a]) if {
	lib.overlaps(a, "indices:data/write")
} else := sprintf("%s право %q даёт права на уровне кластера", [scope, a]) if {
	lib.overlaps(a, "cluster:")
} else := sprintf("%s право %q не относится к чтению", [scope, a])

deny contains msg if {
	some msg in lib.tenant_violations(input.role)
}

default allow := false

allow if count(deny) == 0
