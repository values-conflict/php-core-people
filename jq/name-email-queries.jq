include "names";

# lists extra commit-search lookups ("author<tab>url-encoded-email" lines) for php.net accounts that no email has linked to GitHub yet
# - input: git-commits.jq output
# - args (--slurpfile): $emailLogins (from the lookups so far), $people (people.php.net display names), $overrides
# - the idea: someone who votes on RFCs but does not commit to php-src with a php.net address may still have authored patches under another address, and
#   the git author name on those commits matches their people.php.net name, so we ask GitHub about exactly those addresses and let merge.jq's
#   display-name match do the rest (addresses we already asked about, and noreply/php.net addresses, are skipped)
$emailLogins[0] as $logins
| (
	[
		(
			$logins
			| to_entries[]
			| select(.value != null)
			| .key
			| capture("^(?<user>[^@]+)@php\\.net$").user
		),
		($overrides[0].phpNetToGithub | keys[]),
		empty
	]
) as $resolved
| (
	[
		$people[0]
		| to_entries[]
		| select(.key | IN($resolved[]) | not)
		| (.value // "" | norm_name | if contains(" ") then . else empty end)
	]
	| unique
) as $names
| [
	.[]
	| .authorEmail as $email
	| select($email | test("@users\\.noreply\\.github\\.com$|@php\\.net$") | not)
	| select($logins | has($email) | not)
	| select(.authorName | norm_name | IN($names[]))
	| $email
]
| unique[]
| [ "author", @uri ]
| @tsv
