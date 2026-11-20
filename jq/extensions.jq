# parses php-src's EXTENSIONS file into one record per current "<username>@php.net" maintainer of each extension
# - input: the whole file as one string (--raw-input --slurp)
# - maintainers live in "PRIMARY MAINTAINER:" (and, inconsistently, sometimes in "MAINTENANCE:"), with continuation lines indented
# - an entry like "Name <user@php.net> (2008 - 2013)" is a former maintainer, so only entries without a range (or with an open-ended one like "(2024 - )") count
[
	splits("\n-{20,}\n")
	| select(test("(^|\n)EXTENSION:"))
	| capture("(?:^|\n)EXTENSION:\\s+(?<extension>\\S+)") as { $extension }
	| scan("(?:PRIMARY MAINTAINER|MAINTENANCE):[^\n]*(?:\n[ \t]+[^\n]+)*")
	| sub("^(?:PRIMARY MAINTAINER|MAINTENANCE):\\s*"; "")
	| match("(?<name>[^<,\n]+?)\\s*<(?<user>[a-z0-9._-]+)@php\\.net>(?:\\s*\\((?<range>[^)]*)\\))?"; "g")
	| .captures
	| map({ key: .name, value: .string })
	| from_entries
	| select(.range == null or (.range | test("-\\s*$")))
	| {
		$extension,
		phpNetUsername: .user,
		name: (.name | gsub("^\\s+|\\s+$"; "")),
	}
]
| unique_by([ .extension, .phpNetUsername ])
