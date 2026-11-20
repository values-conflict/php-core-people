# lists every php.net username we have a reason to look up on people.php.net, one per line
# - args: $rfcVotes, $extensions, $gitCommits, $overrides (all --slurpfile), --arg since
# - a username is interesting if it voted on an RFC since $since, maintains an extension, committed to php-src with its php.net address, or has a manual override
[
	(
		$rfcVotes[0][].voters
		| to_entries[]
		| select(.value == null or .value >= $since)
		| .key
	),
	$extensions[0][].phpNetUsername,
	(
		$gitCommits[0][]
		| .authorEmail, .committerEmail
		| capture("^(?<user>[^@]+)@php\\.net$").user
	),
	($overrides[0].phpNetToGithub | keys[]),
	empty
]
| unique[]
| select(test("^[a-z0-9._-]+$"))
# excluded people are not even looked up
| select(. as $user | (($overrides[0].excluded // []) | map(ascii_downcase) | index($user)) == null)
