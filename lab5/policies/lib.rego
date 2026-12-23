# Общие функции для разбора прав ролей OpenSearch.
# Группы действий (action groups) берутся из data.opensearch.action_groups,
# куда Ansible выгружает их из Security REST API OpenSearch.
package roles.lib

default action_groups := {}

action_groups := data.opensearch.action_groups

is_group(name) if action_groups[name]

# Граф вложенности групп: группа -> группы, которые в неё входят
group_graph[name] := children if {
	some name, group in action_groups
	children := {child | some child in group.allowed_actions; is_group(child)}
}

# Разворачивает список прав в набор конкретных действий (с учётом вложенных групп)
expand(entries) := direct | nested if {
	direct := {a | some a in entries; not is_group(a)}
	start := {a | some a in entries; is_group(a)}
	reachable := graph.reachable(group_graph, start)
	nested := {a |
		some g in reachable
		some a in action_groups[g].allowed_actions
		not is_group(a)
	}
}

# Имя без двоеточия и не "*" должно быть группой, иначе OpenSearch его не поймёт
unknown_groups(entries) := {a |
	some a in entries
	not is_group(a)
	not contains(a, ":")
	a != "*"
}

# Часть шаблона до первой звёздочки
literal_prefix(p) := substring(p, 0, indexof(p, "*")) if contains(p, "*")

literal_prefix(p) := p if not contains(p, "*")

# Шаблон целиком лежит внутри пространства prefix
within(p, prefix) if startswith(literal_prefix(p), prefix)

# Шаблон задевает хотя бы одно действие из пространства prefix
overlaps(p, prefix) if startswith(literal_prefix(p), prefix)

overlaps(p, prefix) if {
	contains(p, "*")
	startswith(prefix, literal_prefix(p))
}

# Шаблон покрывает конкретное действие
covers(p, action) if glob.match(p, [], action)

# Все действия роли: кластерные и индексные вместе
cluster_actions(role) := expand(object.get(role, "cluster_permissions", []))

index_actions(perm) := expand(object.get(perm, "allowed_actions", []))

index_permissions(role) := object.get(role, "index_permissions", [])

all_entries(role) := array.concat(
	object.get(role, "cluster_permissions", []),
	[a | some perm in index_permissions(role); some a in object.get(perm, "allowed_actions", [])],
)

# Регулярные выражения в index_patterns (вида /.../) политикой не разбираются
is_regex(p) if startswith(p, "/")

# Какую политику применять к какой роли OpenSearch (используется в report)
role_kinds := {
	"logs_writer": "writer",
	"logs_reader": "reader",
	"cluster_admin": "cluster_admin",
}

default opensearch_roles := {}

opensearch_roles := data.opensearch.roles

# Имена data streams, выгруженные из OpenSearch (GET _data_stream)
default data_stream_names := []

data_stream_names := [s.name | some s in data.opensearch.data_streams.data_streams]

# Доступ к тенантам Dashboards ни одной из трёх ролей по заданию не нужен,
# а через него можно выдать права в обход index_permissions
tenant_violations(role) := {msg |
	some t in object.get(role, "tenant_permissions", [])
	msg := sprintf("права на тенанты Dashboards %v этой роли не нужны", [object.get(t, "tenant_patterns", [])])
}
