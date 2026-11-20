# prints "username<tab>display name" for a people.php.net profile page (the name is empty when there is none)
# - input: the profile page as one string (--raw-input --slurp), --arg user
def html_unescape:
	gsub("&#(?<dec>[0-9]+);"; [ .dec | tonumber ] | implode)
	| gsub("&quot;"; "\"")
	| gsub("&lt;"; "<")
	| gsub("&gt;"; ">")
	| gsub("&amp;"; "&")
;

[
	$user,
	(
		(capture("<h1 property=\"foaf:name\">(?<name>[^<]*)</h1>") // { name: "" }).name
		| html_unescape
		| gsub("^\\s+|\\s+$"; "")
	),
	empty
]
| @tsv
