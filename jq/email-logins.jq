# collapses cached commit-search responses into an email -> GitHub login object
# - input: --slurp of the lookup responses (each is a one-element array of commits, or an empty array)
# - one commit tells us about both its author and its committer, so a single lookup can answer for two emails
# - an email GitHub could not link to an account maps to null (so we know we asked)
[
	.[][]
	| (
		{ email: .commit.author.email, login: .author.login },
		{ email: .commit.committer.email, login: .committer.login },
		empty
	)
	| .email |= ascii_downcase
]
| reduce .[] as $pair (
	{};
	if $pair.login or (has($pair.email) | not) then
		.[$pair.email] = $pair.login
	end
)
