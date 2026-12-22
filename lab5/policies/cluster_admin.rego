# Роль администратора кластера: информация о кластере и изменение его настроек,
# без доступа к данным индексов.
package roles.cluster_admin

import data.roles.lib

# Минимум, который роль обязана уметь
required_actions := {
	"cluster:monitor/health": "получать информацию о кластере",
	"cluster:admin/settings/update": "менять настройки кластера",
}

deny contains msg if {
	some g in lib.unknown_groups(lib.all_entries(input.role))
	msg := sprintf("неизвестная группа действий %q", [g])
}

deny contains msg if {
	some a in lib.cluster_actions(input.role)
	lib.overlaps(a, "indices:data")
	msg := sprintf("кластерное право %q даёт доступ к данным индексов", [a])
}

deny contains msg if {
	some perm in lib.index_permissions(input.role)
	some a in lib.index_actions(perm)
	lib.overlaps(a, "indices:data")
	msg := sprintf("индексное право %q даёт доступ к данным индексов", [a])
}

deny contains msg if {
	some action, what in required_actions
	not granted(action)
	msg := sprintf("роль не позволяет %s (%s)", [what, action])
}

granted(action) if {
	some a in lib.cluster_actions(input.role)
	lib.covers(a, action)
}

default allow := false

allow if count(deny) == 0
