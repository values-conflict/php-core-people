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
#   - $overrides: the manual overrides.json ("phpNetToGithub", "displayNames", and an optional "excluded" list of php.net usernames or GitHub logins to leave out entirely)
# - --arg since: RFC votes older than this (YYYY-MM-DD) do not count
# - --arg generatedAt
# - output: the dataset plus a "report" key describing how each php.net username was resolved (the caller splits it back off)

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
			| .names[$author] += [ $c.authorName ]
		end
		| if $committer and $committer != "web-flow" then
			.committers[$committer] = true
			| .lastCommitDate[$committer] = ([ .lastCommitDate[$committer], $c.committerDate ] | max)
			| .names[$committer] += [ $c.committerName ]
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

| {
	$generatedAt,
	authorities: (
		$logins
		| map(
			. as $login
			| ([ $resolved[] | select(.login == $login) | .phpNetUsername ] | sort) as $phpUsers
			| ([ $phpUsers[] | ($maintained[.] // [])[] ] | unique) as $exts
			| ([ $phpUsers[] | $votes[.] // 0 ] | add // 0) as $rfcVotesCount
			| {
				key: $login,
				value: {
					githubUsername: $login,
					phpNetUsername: $phpUsers[0],
					displayName: (
						$overrides.displayNames[$login]
						// ($phpUsers | map($people[0][.] // empty) | .[0])
						# the most-used git name beats the newest one (which is sometimes just a handle)
						// (
							$git.names[$login] // []
							| group_by(.)
							| if length > 0 then max_by(length)[0] else null end
						)
					),
					roles: [
						(if $git.committers[$login] then "php-src-committer" else empty end),
						(if $rfcVotesCount > 0 then "rfc-voter" else empty end),
						(if ($exts | length) > 0 then "extension-maintainer" else empty end),
						(if $memberSet[$login] then "php-org-member" else empty end),
						empty
					],
					extensions: $exts,
					$rfcVotesCount,
					lastCommitDate: $git.lastCommitDate[$login],
				},
			}
		)
		| from_entries
	),
	unmappedPhpNetUsers: (
		$shown
		| map(select(.login == null))
		| map({
			phpNetUsername,
			rfcVotesCount: ($votes[.phpNetUsername] // 0),
			extensions: ($maintained[.phpNetUsername] // []),
		})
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
		commits: ($commits | length),
		unresolvedEmails: ([ $emailMap | to_entries[] | select(.value == null) | .key ] | length),
	},
}
