extends RefCounted
## Kartendeck und Regeln für Skull King.

const COLORS: Array[String] = ["yellow", "purple", "green", "black"]
const ESCAPE := "escape"
const PIRATE := "pirate"
const TIGRESS := "tigress"
const MERMAID := "mermaid"
const SKULL_KING := "skull_king"
const KRAKEN := "kraken"
const WHITE_WHALE := "white_whale"
const MUTINY := "mutiny"
const PARROT_ECHO := "parrot_echo"
const POWDER_KEG := "powder_keg"


static func create_deck() -> Array[Dictionary]:
	var deck: Array[Dictionary] = []
	for color in COLORS:
		for value in range(1, 15):
			deck.append(_card("number", color, value))
	for i in 5:
		deck.append(_card(ESCAPE, "", 0, i))
	for i in 5:
		deck.append(_card(PIRATE, "", 0, i))
	for i in 2:
		deck.append(_card(MERMAID, "", 0, i))
	deck.append(_card(TIGRESS, "", 0))
	deck.append(_card(SKULL_KING, "", 0))
	deck.append(_card(KRAKEN, "", 0))
	deck.append(_card(WHITE_WHALE, "", 0))
	deck.append(_card(MUTINY, "", 0))
	deck.append(_card(PARROT_ECHO, "", 0))
	deck.append(_card(POWDER_KEG, "", 0))
	return deck


static func shuffle(deck: Array[Dictionary], rng: RandomNumberGenerator) -> void:
	for i in range(deck.size() - 1, 0, -1):
		var j := rng.randi_range(0, i)
		var swap := deck[i]
		deck[i] = deck[j]
		deck[j] = swap


static func can_play(card: Dictionary, hand: Array[Dictionary], led_color: String) -> bool:
	if led_color == "" or is_special(card):
		return true
	for other in hand:
		if is_number(other) and other["color"] == led_color:
			return card.get("color", "") == led_color
	return true


static func is_number(card: Dictionary) -> bool:
	return card.get("type", "") == "number"


static func is_special(card: Dictionary) -> bool:
	return not is_number(card)


static func effective_card(card: Dictionary, previous: Dictionary = {}) -> Dictionary:
	var result := card.duplicate(true)
	if result.get("type", "") != PARROT_ECHO:
		return result
	if previous.is_empty():
		result["type"] = ESCAPE
		result["color"] = ""
		result["value"] = 0
	else:
		result = previous.duplicate(true)
	return result


static func led_color(trick: Array[Dictionary]) -> String:
	var previous := {}
	for entry in trick:
		var card: Dictionary = entry["card"]
		var effective: Dictionary = effective_card(card, previous)
		if is_number(effective):
			return effective["color"]
		previous = effective
	return ""


static func evaluate(trick: Array[Dictionary]) -> Dictionary:
	var result := {
		"winner": -1,
		"destroyed": false,
		"bonus": 0,
		"double": false,
	}
	if trick.is_empty():
		return result

	var entries: Array = []
	var previous := {}
	for entry in trick:
		var copy: Dictionary = entry.duplicate(true)
		copy["effective"] = effective_card(entry["card"], previous)
		entries.append(copy)
		previous = copy["effective"]

	var whale_index := -1
	var kraken_index := -1
	for i in entries.size():
		var type: String = entries[i]["effective"]["type"]
		if type == WHITE_WHALE:
			whale_index = i
		elif type == KRAKEN:
			kraken_index = i
	if kraken_index >= 0 and whale_index < kraken_index:
		result["destroyed"] = true
		return result

	var neutralized := whale_index >= 0
	var mutiny := _has_type(entries, MUTINY)
	if not mutiny and _all_escape(entries):
		return result

	var has_skull_king := _has_type(entries, SKULL_KING)
	var has_mermaid := _has_type(entries, MERMAID)
	var mermaid_catches_king := has_skull_king and has_mermaid and not mutiny and not neutralized

	var led := led_color(trick)
	var best_index := -1
	var best_rank := -INF
	var best_value := -1
	for i in entries.size():
		var card: Dictionary = entries[i]["effective"]
		var rank: Variant = _rank(card, led, mutiny, neutralized, mermaid_catches_king)
		if rank == null:
			continue
		var value: int = int(card.get("value", 0))
		if rank > best_rank or (is_equal_approx(rank, best_rank) and value > best_value):
			best_index = i
			best_rank = rank
			best_value = value
	if best_index < 0:
		return result

	result["winner"] = int(entries[best_index]["id"])
	var winner_card: Dictionary = entries[best_index]["effective"]

	# Bonuspunkte im gewonnenen Stich berechnen
	for entry in entries:
		var eff: Dictionary = entry["effective"]
		if is_number(eff) and int(eff.get("value", 0)) == 14:
			result["bonus"] += 20 if eff.get("color", "") == "black" else 10
	if winner_card["type"] == SKULL_KING:
		for entry in entries:
			if _is_pirate(entry["effective"]):
				result["bonus"] += 30
	elif winner_card["type"] == MERMAID:
		for entry in entries:
			if entry["effective"]["type"] == SKULL_KING:
				result["bonus"] += 40

	var has_pirate_or_skull := false
	for entry in entries:
		var eff: Dictionary = entry["effective"]
		if _is_pirate(eff) or eff["type"] == SKULL_KING:
			has_pirate_or_skull = true
			break
	result["double"] = not has_pirate_or_skull and _has_type(entries, POWDER_KEG)
	return result


static func calculate_score(announcement: int, tricks: int, round_cards: int, bonus: int) -> int:
	if announcement >= 1:
		if tricks == announcement:
			return 20 * tricks + bonus
		return -10 * absi(tricks - announcement)
	if tricks == 0:
		return 10 * round_cards + bonus
	return -10 * round_cards


static func card_name(card: Dictionary) -> String:
	var type: String = card.get("type", "")
	match type:
		"number":
			return "%s %d" % [_color_name(card["color"]), card["value"]]
		ESCAPE:
			return "Flucht"
		PIRATE:
			return "Pirat"
		TIGRESS:
			var mode: String = card.get("tigress_mode", "")
			if mode == "pirate":
				return "Tigress (Pirat)"
			if mode == "escape":
				return "Tigress (Flucht)"
			return "Tigress"
		MERMAID:
			return "Meerjungfrau"
		SKULL_KING:
			return "Skull King"
		KRAKEN:
			return "Kraken"
		WHITE_WHALE:
			return "Weißer Wal"
		MUTINY:
			return "Meuterei"
		PARROT_ECHO:
			return "Papagei-Echo"
		POWDER_KEG:
			return "Pulverfass"
	return "Karte"


static func card_color(card: Dictionary) -> Color:
	match card.get("color", ""):
		"yellow":
			return Color(0.95, 0.72, 0.12)
		"purple":
			return Color(0.48, 0.23, 0.68)
		"green":
			return Color(0.12, 0.55, 0.28)
		"black":
			return Color(0.08, 0.09, 0.11)
	return Color(0.82, 0.69, 0.48)


static func _card(type: String, color: String, value: int, index := -1) -> Dictionary:
	return {
		"id": "%s_%d" % [type, index if index >= 0 else value],
		"type": type,
		"color": color,
		"value": value,
	}


static func _is_pirate(card: Dictionary) -> bool:
	var type: String = card.get("type", "")
	return type == PIRATE or (type == TIGRESS and card.get("tigress_mode", "escape") == "pirate")


static func _rank(card: Dictionary, led: String, mutiny: bool, neutralized: bool, mermaid_catches_king: bool) -> Variant:
	var type: String = card.get("type", "")
	if neutralized:
		if is_number(card):
			return float(card["value"])
		return null
	if type in [MUTINY, KRAKEN, WHITE_WHALE, POWDER_KEG]:
		return null
	if type == ESCAPE:
		return 6.0 if mutiny else 0.0
	if type == MERMAID:
		if mutiny:
			return 2.0
		return 7.0 if mermaid_catches_king else 4.0
	if type == PIRATE:
		return 1.0 if mutiny else 5.0
	if type == SKULL_KING:
		return 0.0 if mutiny else 6.0
	if type == TIGRESS:
		var mode: String = card.get("tigress_mode", "escape")
		if mode == "pirate":
			return 1.0 if mutiny else 5.0
		return 6.0 if mutiny else 0.0
	if not is_number(card):
		return null
	var category := 0.0
	if card["color"] == "black":
		category = 3.0
	elif card["color"] == led:
		category = 2.0
	else:
		category = 1.0
	if mutiny:
		return 5.0 - category - float(card["value"]) / 100.0
	return category + float(card["value"]) / 100.0


static func _has_type(entries: Array, type: String) -> bool:
	for entry in entries:
		if entry["effective"]["type"] == type:
			return true
	return false


static func _all_escape(entries: Array) -> bool:
	for entry in entries:
		if entry["effective"]["type"] not in [ESCAPE, POWDER_KEG]:
			return false
	return true


static func _color_name(color: String) -> String:
	match color:
		"yellow":
			return "Gelb"
		"purple":
			return "Violett"
		"green":
			return "Grün"
		"black":
			return "Schwarz"
	return ""