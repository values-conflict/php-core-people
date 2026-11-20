# collapses what we fetched about candidate GitHub accounts into lowercased login -> { login, names }
# - args (--slurpfile):
#   - $profiles: [ GitHub user objects, as fetched from /users/LOGIN ]
#   - $commits: [ the first few php-src commits (an array each), as fetched with ?author=LOGIN ]
# - names are the profile name plus every php-src commit author name seen for the account, and merge.jq accepts a match when one of them equals the people.php.net name
[
	(
		$profiles[0][]
		| select(.login and .name)
		| { login, name }
	),
	(
		$commits[0][][]
		| select(.author.login)
		| { login: .author.login, name: .commit.author.name }
	),
	empty
]
| group_by(.login | ascii_downcase)
| map({
	key: (.[0].login | ascii_downcase),
	value: {
		login: .[0].login,
		names: (map(.name) | unique),
	},
})
| from_entries
