# lists the commit-search lookups that turn emails into GitHub logins, as "kind<tab>url-encoded-email" lines
# - input: git-commits.jq output
# - we only need the API for committers and for "<username>@php.net" addresses (everything else is only ever a name source)
# - GitHub noreply addresses already carry the login, and "noreply@github.com" is web-flow
# - "kind" is the commits API filter to use: addresses we saw as authors work with "author", the rest with "committer"
# - $overrides (--slurpfile): "<username>@php.net" addresses of accounts pinned in the overrides are not worth asking about
def is_noreply:
	test("@users\\.noreply\\.github\\.com$")
	or . == "noreply@github.com"
;

def is_pinned:
	(capture("^(?<user>[^@]+)@php\\.net$").user // null) as $user
	| $user != null and ($overrides[0].phpNetToGithub | has($user))
;

(
	[ .[] | .authorEmail ] | unique
) as $authorEmails
| [
	.[]
	| (
		.committerEmail,
		(
			.authorEmail,
			.committerEmail
			| select(test("@php\\.net$"))
		),
		empty
	)
	| select(is_noreply or is_pinned | not)
]
| unique[]
| (if IN($authorEmails[]) then "author" else "committer" end) as $kind
| [ $kind, @uri ]
| @tsv
