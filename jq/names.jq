# lowercased and stripped of diacritics/punctuation, so "Marcus  Börger" and "marcus borger" compare equal
def norm_name:
	ascii_downcase
	| gsub("[àáâãäåÀÁÂÃÄÅ]"; "a")
	| gsub("[çÇ]"; "c")
	| gsub("[èéêëÈÉÊË]"; "e")
	| gsub("[ìíîïÌÍÎÏ]"; "i")
	| gsub("[ñÑ]"; "n")
	| gsub("[òóôõöøÒÓÔÕÖØ]"; "o")
	| gsub("[ùúûüÙÚÛÜ]"; "u")
	| gsub("[ýÿÝ]"; "y")
	| gsub("[šŠ]"; "s")
	| gsub("[žŽ]"; "z")
	| gsub("[łŁ]"; "l")
	| gsub("ß"; "ss")
	| gsub("[^a-z0-9 ]+"; " ")
	| split(" ")
	| map(select(length > 0))
	| join(" ")
;

# whether a name has more than one word, going by the whitespace in it as written (so "Louis-Arnaud" is one word, where norm_name would split it)
def multi_word:
	trim
	| test("\\S\\s+\\S")
;

# the name someone currently goes by, from their php-src commits (input: [ { name, date } ], any order, "date" as YYYY-MM-DD)
# - multi-word names only (a lone "Dmitry", or a handle in the name field, proves nothing), unless there is no such name at all
# - most used wins, among the commits in the $days days up to their newest commit, so a rename is picked up within months
#   while a short git config accident does not outvote the real name
# - fewer than $minimum commits in that window is too little to go on, so the whole history counts instead
def git_display_name($days; $minimum):
	def most_used:
		group_by(.name)
		| map({ name: .[0].name, count: length, last: (map(.date) | max) })
		| max_by([ .count, .last, .name ])
		| .name
	;
	map(select(.name | multi_word)) as $named
	| if ($named | length) == 0 then
		if length == 0 then null else most_used end
	else
		(
			($named | map(.date) | max) + "T00:00:00Z"
			| fromdateiso8601 - ($days * 86400)
			| strftime("%Y-%m-%d")
		) as $cutoff
		| ($named | map(select(.date >= $cutoff))) as $recent
		| if ($recent | length) >= $minimum then $recent else $named end
		| most_used
	end
;
