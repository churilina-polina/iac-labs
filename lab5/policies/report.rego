# Проверка ролей, которые реально заведены в OpenSearch.
# Роли и группы действий лежат в data.opensearch, их выгружает Ansible.
package roles.report

import data.roles.lib

roles[name] := result if {
	some name, kind in lib.role_kinds
	role := lib.opensearch_roles[name]
	violations := data.roles[kind].deny with input as {"role": role}
	result := {
		"policy": kind,
		"allow": count(violations) == 0,
		"violations": violations,
	}
}

roles[name] := {"policy": kind, "allow": false, "violations": {"роль не найдена в OpenSearch"}} if {
	some name, kind in lib.role_kinds
	not lib.opensearch_roles[name]
}

default allow := false

allow if every _, r in roles { r.allow }
