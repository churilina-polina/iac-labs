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

# В кластерных правах допустимы только действия над кластером (cluster:*)
deny contains msg if {
	some a in lib.cluster_actions(input.role)
	not lib.within(a, "cluster:")
	msg := violation("кластерное", a, "не относится к кластеру")
}

# На индексы роль может только смотреть состояние (indices:monitor/*):
# индексное администрирование вроде indices:admin/delete уничтожает данные
deny contains msg if {
	some perm in lib.index_permissions(input.role)
	some a in lib.index_actions(perm)
	not lib.within(a, "indices:monitor")
	msg := violation("индексное", a, "не нужно: на индексы разрешён только просмотр состояния (indices:monitor/*)")
}

violation(scope, a, _) := sprintf("%s право %q даёт доступ к данным индексов", [scope, a]) if {
	lib.overlaps(a, "indices:data")
}

violation(scope, a, reason) := sprintf("%s право %q %s", [scope, a, reason]) if {
	not lib.overlaps(a, "indices:data")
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

deny contains msg if {
	some msg in lib.tenant_violations(input.role)
}

default allow := false

allow if count(deny) == 0
