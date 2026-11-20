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
