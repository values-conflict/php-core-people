include "names";

# combines everything we fetched into the final dataset
# - args (all --slurpfile, so each is a one-element array):
#   - $gitCommits: git-commits.jq output
#   - $emailLogins: email-logins.jq output (email -> GitHub login or null)
#   - $orgMembers: logins of the public members of the "php" org
#   - $contributors: [ { login, contributions } ] for php/php-src
#   - $extensions: extensions.jq output
#   - $rfcVotes: [ { slug, voters: { phpNetUsername: "YYYY-MM-DD" | null } } ]
#   - $people: phpNetUsername -> display name (or null), scraped from people.php.net
#   - $packagist: phpNetUsername -> [ GitHub owners of the packages under the Packagist vendor of that name ] (may be empty)
#   - $gravatar: phpNetUsername -> GitHub login verified on the Gravatar profile of "<username>@php.net" (may be empty)
#   - $evidence: lowercased GitHub login -> { login, names: [ profile name and php-src commit author names ] } (may be empty), for the same-handle check
#   - $profiles: GitHub profiles fetched so far ([ { login, name, ... } ], may be empty), for display names
#   - $overrides: the manual overrides.json:
#     - "phpNetToGithub": php.net username -> GitHub login (or null)
#     - "displayNames": GitHub login or php.net username -> display name
#     - "otherGithubUsernames": primary GitHub login -> [ more logins of the same person ]
#     - "excluded": php.net usernames or GitHub logins to leave out entirely (optional)
# - --arg since: RFC votes older than this (YYYY-MM-DD) do not count
# - --arg generatedAt
# - output: the dataset (one entry in "people" per person, however many GitHub accounts or none) plus a "report" key describing
#   how each php.net username was resolved (the caller splits it back off)

# the first of a list of { via, name } candidates that has a name
def first_named:
	map(select(.name != null))
	| .[0] // { via: null, name: null }
;

# the roles that hold for someone, in a fixed order
def roles($committer; $rfcVotesCount; $exts; $member):
	[
		(if $committer then "php-src-committer" else empty end),
		(if $rfcVotesCount > 0 then "rfc-voter" else empty end),
		(if ($exts | length) > 0 then "extension-maintainer" else empty end),
		(if $member then "php-org-member" else empty end),
		empty
	]
;

# "12345+login@users.noreply.github.com" (the id prefix is optional on old addresses)
def noreply_parts:
	capture("^(?:(?<id>[0-9]+)\\+)?(?<login>[^@]+)@users\\.noreply\\.github\\.com$")
	| select(.login | endswith("[bot]") | not)
;

# the login a manual override pins a "<username>@php.net" address to (null for anything else)
def pinned_login($overrides):
	(capture("^(?<user>[^@]+)@php\\.net$").user // null) as $user
	| if $user then $overrides.phpNetToGithub[$user] else null end
;

$gitCommits[0] as $commits
| $overrides[0] as $overrides
| $orgMembers[0] as $members
| ($contributors[0] | map(.login)) as $contributorLogins
| $emailLogins[0] as $apiLogins

# GitHub account id -> newest login seen in a noreply address (the id survives renames, so one person's old and new logins collapse into one)
| (
	[
		$commits[]
		| .committerEmail, .authorEmail
		| noreply_parts
		| select(.id != null)
	]
	| unique_by(.id)
	| map({ key: .id, value: .login })
	| from_entries
) as $idLogin

# canonical casing for logins (noreply addresses and manual overrides are not guaranteed to match what GitHub calls the account)
| (
	[
		# these two are what people typed, so anything GitHub told us about the casing wins over them (later entries win)
		(($overrides.otherGithubUsernames // {}) | to_entries[] | .key, .value[]),
		($apiLogins[] | strings),
		$members[],
		$contributorLogins[],
		($overrides.phpNetToGithub[] | strings),
		empty
	]
	| map({ key: ascii_downcase, value: . })
	| from_entries
) as $canonical

# every email we saw in the window -> GitHub login (or null)
| (
	[ $commits[] | .authorEmail, .committerEmail ]
	| unique
	| map({
		key: .,
		value: (
			(
				if . == "noreply@github.com" then
					"web-flow"
				else
					(noreply_parts | if .id then $idLogin[.id] else .login end) // $apiLogins[.] // pinned_login($overrides)
				end
			)
			| if . then
				$canonical[ascii_downcase] // .
			end
		),
	})
	| from_entries
) as $emailMap

# per-login facts from the commit history (commits are newest-first)
| (
	reduce $commits[] as $c (
		{ committers: {}, lastCommitDate: {}, names: {} };
		($emailMap[$c.authorEmail]) as $author
		| ($emailMap[$c.committerEmail]) as $committer
		| if $author then
			.lastCommitDate[$author] = ([ .lastCommitDate[$author], $c.authorDate ] | max)
			| .names[$author] += [ { name: $c.authorName, date: $c.authorDate } ]
		end
		| if $committer and $committer != "web-flow" then
			.committers[$committer] = true
			| .lastCommitDate[$committer] = ([ .lastCommitDate[$committer], $c.committerDate ] | max)
			| .names[$committer] += [ { name: $c.committerName, date: $c.committerDate } ]
		end
	)
) as $git

# normalized git name -> logins that have used it (multi-word names only, a lone "Dmitry" proves nothing)
| (
	[
		$git.names
		| to_entries[]
		| .key as $login
		| .value
		| map(.name)
		| unique[]
		| norm_name
		| select(contains(" "))
		| { name: ., $login }
	]
	| group_by(.name)
	| map({ key: .[0].name, value: (map(.login) | unique) })
	| from_entries
) as $nameIndex

# php.net username -> login, from "<username>@php.net" addresses we resolved (null when GitHub could not link the address)
# - includes addresses we only know from lookups, ie, ones whose commits are older than the git window
| (
	(
		$apiLogins
		| map_values(if . then $canonical[ascii_downcase] // . end)
	) + $emailMap
	| to_entries
	| map(select(.key | test("@php\\.net$")))
	| map({ key: (.key | capture("^(?<user>[^@]+)@").user), value: .value })
	| from_entries
) as $bridge

# php.net username -> number of RFCs voted on since the cutoff
| (
	[
		$rfcVotes[0][]
		| .voters
		| to_entries[]
		| select(.value == null or .value >= $since)
		| .key
	]
	| group_by(.)
	| map({ key: .[0], value: length })
	| from_entries
) as $votes

# php.net username -> [extension, ...] (current maintainers only, see extensions.jq)
| (
	$extensions[0]
	| group_by(.phpNetUsername)
	| map({ key: .[0].phpNetUsername, value: (map(.extension) | unique) })
	| from_entries
) as $maintained

| (
	[
		($votes | keys[]),
		($maintained | keys[]),
		($bridge | keys[]),
		($overrides.phpNetToGithub | keys[]),
		empty
	]
	| unique
) as $users

# resolve every php.net username: manual override, then the email bridge, then a unique (multi-word) display name match,
# then a same-handle match that the evidence confirms (the GitHub account named like the php.net username has a profile name or a php-src commit author name equal to the people.php.net name),
# then the one public member of the php org whose profile name equals the people.php.net name (more than one means we do not know),
# then the one owner of the Packagist packages under a vendor named like the php.net username whose profile name equals the people.php.net name,
# then the GitHub account that the Gravatar profile of the user's php.net address lists as a verified account
| (
	$users
	| map(
		. as $user
		| (
			$people[0][$user] // ""
			| norm_name
			| if contains(" ") then . else "" end
		) as $name
		| (
			if $overrides.phpNetToGithub | has($user) then
				{ login: ($overrides.phpNetToGithub[$user] | if . then $canonical[ascii_downcase] // . end), via: "override" }
			elif $bridge[$user] then
				{ login: $bridge[$user], via: "email" }
			else (
				($nameIndex[$name] // []) as $candidates
				| (
					if ($candidates | length) > 1 then
						$candidates | map(select(IN($contributorLogins[])))
					else
						$candidates
					end
				) as $narrowed
				| (if $name != "" then $evidence[0][$user] else null end) as $handle
				| (
					if $name != "" then
						[
							$members[]
							| select($evidence[0][ascii_downcase].names // [] | map(norm_name) | index($name) != null)
						]
					else [] end
				) as $memberMatches
				| (
					if $name != "" then
						[
							($packagist[0][$user] // [])[]
							| select($evidence[0][ascii_downcase].names // [] | map(norm_name) | index($name) != null)
						]
					else [] end
				) as $ownerMatches
				| ($gravatar[0][$user] // null) as $gravatarLogin
				| if ($narrowed | length) == 1 then
					{ login: $narrowed[0], via: "name" }
				elif $handle and ($handle.names | map(norm_name) | index($name)) != null then
					{ login: $handle.login, via: "handle" }
				elif ($memberMatches | length) == 1 then
					{ login: $memberMatches[0], via: "member" }
				elif ($ownerMatches | length) == 1 then
					{ login: $evidence[0][$ownerMatches[0] | ascii_downcase].login, via: "packagist" }
				elif $gravatarLogin then
					{ login: ($canonical[$gravatarLogin | ascii_downcase] // $gravatarLogin), via: "gravatar" }
				else
					{ login: null, via: "unmapped", hasName: ($name != "") }
				end
			) end
		)
		| { phpNetUsername: $user } + .
	)
) as $resolved

# people to leave out entirely: the php.net usernames and GitHub logins listed under "excluded" (lowercased), plus the login each excluded php.net username resolved to
| (
	(($overrides.excluded // []) | map(ascii_downcase)) as $excluded
	| [
		$excluded[],
		($resolved[] | select(.phpNetUsername | IN($excluded[])) | .login | strings | ascii_downcase),
		empty
	]
) as $hidden
| (
	$resolved
	| map(select(
		(.phpNetUsername | IN($hidden[]) | not)
		and ((.login // "" | ascii_downcase) | IN($hidden[]) | not)
	))
) as $shown

| ($members | map({ key: ., value: true }) | from_entries) as $memberSet

# php.net usernames that committed to php-src under their "@php.net" address (the only way to know that about people we could not map)
| (
	[
		$commits[]
		| .committerEmail
		| (capture("^(?<user>[^@]+)@php\\.net$") // empty)
		| .user
	]
	| unique
) as $phpNetCommitters

# lowercased GitHub login -> profile name (multi-word ones only, a lone "Dmitry" proves nothing)
| (
	[
		$profiles[0][]
		| select(.login and ((.name // "") | multi_word))
		| { key: (.login | ascii_downcase), value: (.name | trim) }
	]
	| from_entries
) as $profileNames

# primary GitHub login -> the other logins of the same person, and the other way round (lowercased other login -> primary login)
| (
	($overrides.otherGithubUsernames // {})
	| to_entries
	| map({ key: ($canonical[.key | ascii_downcase] // .key), value: (.value | map($canonical[ascii_downcase] // .)) })
	| from_entries
) as $others
| (
	$others
	| to_entries
	| map(.key as $primary | .value[] | { key: ascii_downcase, value: $primary })
	| from_entries
) as $primaryOf

| (
	[
		($git.committers | keys[]),
		$members[],
		(
			$resolved[]
			| select(.login)
			| select(($votes[.phpNetUsername] // 0) > 0 or ($maintained[.phpNetUsername] // [] | length) > 0)
			| .login
		),
		empty
	]
	| unique
	| map(select(ascii_downcase | IN($hidden[]) | not))
) as $logins

# one entry per person: everyone we found a GitHub account for (accounts that belong together are one person, the first login is the primary one)
# plus everyone we did not, with their name coming from the first of these that has one:
# the manual override, people.php.net, the GitHub profile name, and the name used in recent php-src commits (see git_display_name)
| (
	(
		(
			[
				($logins[] | select($primaryOf[ascii_downcase] == null)),
				($others | keys[])
			]
			| unique
			| map(select(ascii_downcase | IN($hidden[]) | not))
		)
		| map(
			. as $primary
			| ([ $primary ] + ($others[$primary] // []) | map(select(ascii_downcase | IN($hidden[]) | not))) as $accounts
			| ([ $resolved[] | select(.login | IN($accounts[])) | .phpNetUsername ] | sort) as $phpUsers
			| ([ $phpUsers[] | ($maintained[.] // [])[] ] | unique) as $exts
			| ([ $phpUsers[] | $votes[.] // 0 ] | add // 0) as $rfcVotesCount
			| (
				[
					{ via: "override", name: ([ $accounts[], ($phpUsers[0] // empty) ] | map($overrides.displayNames[.] // empty) | .[0]) },
					{ via: "people", name: ($phpUsers | map($people[0][.] // empty) | .[0]) },
					{ via: "profile", name: ([ $accounts[] | $profileNames[ascii_downcase] // empty ] | .[0]) },
					{ via: "git", name: ([ $accounts[] | ($git.names[.] // [])[] ] | git_display_name(180; 3)) },
					empty
				]
				| first_named
			) as $name
			| {
				nameVia: $name.via,
				phpNetUsernames: $phpUsers,
				person: {
					displayName: $name.name,
					githubUsernames: $accounts,
					phpNetUsername: $phpUsers[0],
					roles: roles(
						any($accounts[]; $git.committers[.]);
						$rfcVotesCount;
						$exts;
						any($accounts[]; $memberSet[.])
					),
					extensions: $exts,
					$rfcVotesCount,
					lastCommitDate: ([ $accounts[] | $git.lastCommitDate[.] // empty ] | max),
				},
			}
		)
	) + (
		$shown
		| map(select(.login == null))
		| map(
			.phpNetUsername as $user
			| ($votes[$user] // 0) as $rfcVotesCount
			| ($maintained[$user] // []) as $exts
			| (
				[
					{ via: "override", name: $overrides.displayNames[$user] },
					{ via: "people", name: $people[0][$user] },
					empty
				]
				| first_named
			) as $name
			| {
				nameVia: $name.via,
				phpNetUsernames: [ $user ],
				person: {
					displayName: $name.name,
					githubUsernames: [],
					phpNetUsername: $user,
					roles: roles($user | IN($phpNetCommitters[]); $rfcVotesCount; $exts; false),
					extensions: $exts,
					$rfcVotesCount,
					lastCommitDate: null,
				},
			}
		)
	)
) as $entries

| {
	$generatedAt,
	people: (
		$entries
		| map(.person)
		| sort_by([ (.githubUsernames | length) == 0, (.githubUsernames[0] // "" | ascii_downcase), .phpNetUsername ])
	),
	report: {
		resolution: $shown,
		unmappedUsers: [ $shown[] | select(.via == "unmapped") | .phpNetUsername ],
		# unmapped users with a usable display name, most votes first, so the caller can go looking for corroborating evidence on GitHub
		historyCandidates: (
			[
				$shown[]
				| select(.via == "unmapped" and .hasName)
				| { phpNetUsername, rfcVotesCount: ($votes[.phpNetUsername] // 0) }
			]
			| sort_by(-.rfcVotesCount, .phpNetUsername)
		),
		# how many display names came from each source
		displayNames: (
			$entries
			| group_by(.nameVia)
			| map({ key: (.[0].nameVia // "none"), value: length })
			| from_entries
		),
		# accounts whose profile name could supply the display name (nothing better had one), so the caller can fetch those profiles
		profileCandidates: (
			[
				$entries[]
				| select(.nameVia | IN("override", "people") | not)
				| .person.githubUsernames[]
			]
			| unique
		),
		# people with more than one php.net username (the dataset has room for one, so the first is shown)
		multiplePhpNetUsernames: [ $entries[] | select(.phpNetUsernames | length > 1) | .phpNetUsernames ],
		commits: ($commits | length),
		unresolvedEmails: ([ $emailMap | to_entries[] | select(.value == null) | .key ] | length),
	},
}
