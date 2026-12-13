extends Minigame
## Skull King: drei schnelle Runden mit Ansage, Bedienzwang und Sonderkarten.
## Der Server verteilt Karten, prüft Ansagen und Züge und wertet jeden Stich aus.

const CardDeck := preload("res://minigames/skull_king/card_deck.gd")
const CharacterScene := preload("res://core/character/character.tscn")
const CmdLine := preload("res://core/cmdline.gd")
const SurfaceMaterial := preload("res://core/surface_material.gd")

const ROUND_CARDS: Array[int] = [2, 4, 6]
const BID_TIME := 12.0
const PLAY_TIME := 10.0
const ROUND_RESULT_TIME := 3.0
const TRICK_PAUSE := 1.4
const NPC_NAMES: Array[String] = ["Käpt'n Klipp", "Pirat Paula", "Seemann Sprotte"]
const NPC_COLORS: Array[Color] = [
	Color(0.55, 0.15, 0.12),
	Color(0.12, 0.35, 0.58),
	Color(0.18, 0.48, 0.25),
]

enum Phase { BIDDING, PLAYING, ROUND_END, DONE }

var _rng := RandomNumberGenerator.new()
var _all_ids: Array[int] = []
var _active_ids: Array[int] = []
var _npc_ids: Array[int] = []
var _characters: Dictionary = {}
var _hands: Dictionary = {}
var _bids: Dictionary = {}
var _scores: Dictionary = {}
var _tricks: Dictionary = {}
var _local_tricks: Dictionary = {}
var _bonus: Dictionary = {}
var _trick: Array[Dictionary] = []
var _phase := Phase.BIDDING
var _round_index := 0
var _round_cards := 0
var _phase_timer := 0.0
var _turn_timer := 0.0
var _trick_pause := 0.0
var _sync_timer := 0.0
var _current_id := -1
var _trick_starter := -1
var _last_result := ""
var _is_bot := false
var _bot_timer := 0.0

var _my_hand: Array[Dictionary] = []
var _local_bids: Dictionary = {}
var _local_scores: Dictionary = {}
var _local_trick: Array[Dictionary] = []
var _local_phase := Phase.BIDDING
var _local_round := 0
var _local_cards := 0
var _local_timer := 0.0
var _local_current := -1
var _local_last_result := ""
var _tigress_pending: Dictionary = {}

var _card_root: Node3D
var _card_visuals: Dictionary = {}
var _hud: CanvasLayer
var _status_label: Label
var _score_label: Label
var _bid_box: HBoxContainer
var _card_box: HBoxContainer
var _tigress_box: HBoxContainer
var _camera: Camera3D


func setup(p_players: Array[int], _p_teams: Array) -> void:
	_rng.seed = GameManager.round_seed
	_is_bot = CmdLine.has_flag("bot") and not NetworkManager.is_dedicated_server()
	_all_ids.assign(p_players)
	_active_ids.assign(p_players)
	_build_ship()
	_add_npcs()
	_add_characters()
	_position_camera()
	for id in _all_ids:
		_scores[id] = 0	
	if not NetworkManager.is_dedicated_server():
		_build_hud()
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE


func start() -> void:
	if is_server():
		_start_round(1)


func on_player_left(id: int) -> void:
	if not is_server():
		return
	_active_ids.erase(id)
	_hands.erase(id)
	_bids.erase(id)
	if id == _current_id:
		_advance_current()
	rpc_clients(&"_rpc_state", _state_data())
	_apply_state(_state_data())


func force_finish() -> void:
	if is_server():
		_finish_game()


func _process(delta: float) -> void:
	if is_server():
		_server_tick(delta)
	if _is_bot and is_participant():
		_bot_tick(delta)
	if not NetworkManager.is_dedicated_server():
		_update_hud()
		_update_card_visuals()


func _server_tick(delta: float) -> void:
	if _phase == Phase.DONE:
		return
	_phase_timer = maxf(0.0, _phase_timer - delta)
	_sync_timer -= delta
	if _phase == Phase.BIDDING:
		if _bids.size() >= _active_ids.size() or _phase_timer <= 0.0:
			_finish_bidding()
	elif _phase == Phase.PLAYING:
		if _trick_pause > 0.0:
			_trick_pause = maxf(0.0, _trick_pause - delta)
			if _trick_pause <= 0.0:
				_start_next_trick_or_round()
		else:
			_turn_timer = maxf(0.0, _turn_timer - delta)
			if _turn_timer <= 0.0:
				_play_auto_card(_current_id)
	elif _phase == Phase.ROUND_END and _phase_timer <= 0.0:
		if _round_index >= ROUND_CARDS.size():
			_finish_game()
		else:
			_start_round(_round_index + 1)
	if _sync_timer <= 0.0:
		_sync_timer = 0.2
		rpc_clients(&"_rpc_state", _state_data())


func _start_round(round_index: int) -> void:
	_round_index = round_index
	_round_cards = ROUND_CARDS[round_index - 1]
	_phase = Phase.BIDDING
	_phase_timer = BID_TIME
	_turn_timer = 0.0
	_trick_pause = 0.0
	_bids.clear()
	_hands.clear()
	_tricks.clear()
	_bonus.clear()
	_trick.clear()
	_last_result = ""
	for id in _active_ids:
		_tricks[id] = 0
		_bonus[id] = 0

	var deck := CardDeck.create_deck()
	CardDeck.shuffle(deck, _rng)
	var offset := 0
	for id in _active_ids:
		var hand: Array[Dictionary] = []
		for i in _round_cards:
			hand.append(deck[offset])
			offset += 1
		_hands[id] = hand
		if id in _npc_ids:
			_bids[id] = _choose_bid(id)
		elif id == local_id():
			_my_hand = hand
		else:
			_send_hand(id, hand)
	_current_id = -1
	_trick_starter = -1
	_sync_state()


func _send_hand(id: int, hand: Array[Dictionary]) -> void:
	if NetworkManager.is_dedicated_server():
		_rpc_hand.rpc_id(id, hand)
	else:
		_rpc_hand.rpc_id(id, hand)


func _finish_bidding() -> void:
	if _phase != Phase.BIDDING:
		return
	for id in _active_ids:
		if not _bids.has(id):
			_bids[id] = _choose_bid(id)
	_phase = Phase.PLAYING
	_phase_timer = 0.0
	_trick_starter = (_round_index - 1) % _active_ids.size()
	_current_id = _active_ids[_trick_starter]
	_turn_timer = PLAY_TIME
	_trick.clear()
	_last_result = "Stichansagen abgeschlossen"
	_sync_state()


func _start_next_trick_or_round() -> void:
	if _hands.values().all(func(hand: Array) -> bool: return hand.is_empty()):
		_finish_round()
		return
	_trick.clear()
	_current_id = _active_ids[_trick_starter]
	_turn_timer = PLAY_TIME
	_last_result = ""
	_sync_state()


func _finish_round() -> void:
	_phase = Phase.ROUND_END
	_phase_timer = ROUND_RESULT_TIME
	_current_id = -1
	for id in _active_ids:
		var points := CardDeck.calculate_score(_bids[id], _tricks[id], _round_cards, _bonus[id])
		_scores[id] += points
	_last_result = "Runde %d beendet" % _round_index
	_sync_state()


func _finish_game() -> void:
	if _phase == Phase.DONE:
		return
	_phase = Phase.DONE
	_current_id = -1
	var real_scores := {}
	for id in players:
		real_scores[id] = _scores.get(id, 0)
	_sync_state()
	finish(make_ranking(real_scores))


func _play_auto_card(id: int) -> void:
	if not _active_ids.has(id) or _hands.get(id, []).is_empty():
		_advance_current()
		return
	var selection := _choose_card(id)
	if selection.is_empty():
		_advance_current()
		return
	_apply_card(id, selection["card"], selection["mode"])


func _apply_card(id: int, card: Dictionary, mode: String) -> void:
	if _phase != Phase.PLAYING or id != _current_id:
		return
	var hand := _get_hand(id)
	var hand_index := _find_card(hand, card["id"])
	if hand_index < 0:
		return
	var actual := hand[hand_index].duplicate(true)
	if actual["type"] == CardDeck.TIGRESS:
		if mode not in ["pirate", "escape"]:
			return
		actual["tigress_mode"] = mode
	var led := CardDeck.led_color(_trick)
	if not CardDeck.can_play(actual, hand, led):
		return
	hand.remove_at(hand_index)
	_hands[id] = hand
	if id != local_id() and id not in _npc_ids:
		_send_hand(id, hand)
	var previous: Dictionary = {} if _trick.is_empty() else _trick[-1]["effective"]
	var effective := CardDeck.effective_card(actual, previous)
	_trick.append({ "id": id, "card": actual, "effective": effective })
	_last_result = "%s spielt %s" % [_display_name(id), CardDeck.card_name(effective)]
	_turn_timer = PLAY_TIME
	if _trick.size() >= _active_ids.size():
		_resolve_trick()
	else:
		_advance_current()
	_sync_state()


func _resolve_trick() -> void:
	var result := CardDeck.evaluate(_trick)
	var winner: int = result["winner"]
	if result["destroyed"]:
		_last_result = "Der Kraken zerstört den Stich!"
	elif winner < 0:
		_last_result = "Niemand gewinnt den Stich."
	else:
		_tricks[winner] += 2 if result["double"] else 1
		_bonus[winner] += int(result["bonus"])
		_last_result = "%s gewinnt den Stich!" % _display_name(winner)
		if result["double"]:
			_last_result += " Das Pulverfass zählt doppelt."
	_trick_pause = TRICK_PAUSE
	_current_id = -1
	if winner >= 0:
		_trick_starter = _active_ids.find(winner)
	else:
		_trick_starter = (_trick_starter + 1) % _active_ids.size()


func _advance_current() -> void:
	if _active_ids.is_empty():
		return
	var index := _active_ids.find(_current_id)
	if index < 0:
		index = _trick_starter
	for offset in range(1, _active_ids.size() + 1):
		var next_index := (index + offset) % _active_ids.size()
		var id: int = _active_ids[next_index]
		if not _hands.get(id, []).is_empty():
			_current_id = id
			_turn_timer = PLAY_TIME
			return
	_current_id = -1


func _choose_bid(id: int) -> int:
	var hand := _get_hand(id)
	var strong := 0
	for card in hand:
		if card["type"] in [CardDeck.PIRATE, CardDeck.MERMAID, CardDeck.SKULL_KING]:
			strong += 1
		elif card["type"] == "number" and (card["value"] >= 11 or card["color"] == "black"):
			strong += 1
	var bid := clampi((strong + 1) / 2, 0, _round_cards)
	if _rng.randf() < 0.35:
		bid = clampi(bid + (1 if _rng.randf() < 0.5 else -1), 0, _round_cards)
	return bid


func _choose_card(id: int) -> Dictionary:
	var hand := _get_hand(id)
	if hand.is_empty():
		return {}
	var led := CardDeck.led_color(_trick)
	var valid: Array[Dictionary] = []
	for card in hand:
		if CardDeck.can_play(card, hand, led):
			valid.append(card)
	if valid.is_empty():
		return {}
	var want_high: bool = _tricks.get(id, 0) < _bids.get(id, 0)
	valid.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return _card_strength(a) > _card_strength(b) if want_high else _card_strength(a) < _card_strength(b))
	var card := valid[0]
	var mode := ""
	if card["type"] == CardDeck.TIGRESS:
		mode = "pirate" if want_high else "escape"
	return { "card": card, "mode": mode }


func _card_strength(card: Dictionary) -> float:
	match card["type"]:
		"number":
			return float(card["value"]) + (20.0 if card["color"] == "black" else 0.0)
		CardDeck.SKULL_KING:
			return 100.0
		CardDeck.MERMAID:
			return 90.0
		CardDeck.PIRATE:
			return 80.0
		CardDeck.TIGRESS:
			return 70.0
		CardDeck.WHITE_WHALE:
			return 60.0
		CardDeck.MUTINY:
			return 50.0
		CardDeck.PARROT_ECHO:
			return 40.0
		CardDeck.POWDER_KEG:
			return 10.0
		CardDeck.KRAKEN:
			return 35.0
		CardDeck.ESCAPE:
			return 0.0
	return 0.0

func _get_hand(id: int) -> Array[Dictionary]:
	var hand: Array[Dictionary] = []
	hand.assign(_hands.get(id, []))
	return hand

func _find_card(hand: Array[Dictionary], card_id: String) -> int:
	for i in hand.size():
		if hand[i]["id"] == card_id:
			return i
	return -1


func _bot_tick(delta: float) -> void:
	if not is_participant():
		return
	_bot_timer -= delta
	if _bot_timer > 0.0:
		return
	_bot_timer = 0.45
	if _local_phase == Phase.BIDDING and not _local_bids.has(local_id()):
		rpc_server(&"_rpc_bid", _choose_local_bid())
	elif _local_phase == Phase.PLAYING and _local_current == local_id():
		var selection := _choose_local_card()
		if not selection.is_empty():
			rpc_server(&"_rpc_play", selection["card"], selection["mode"])


func _choose_local_bid() -> int:
	var strong := 0
	for card in _my_hand:
		if card["type"] in [CardDeck.PIRATE, CardDeck.MERMAID, CardDeck.SKULL_KING]:
			strong += 1
		elif card["type"] == "number" and (card["value"] >= 11 or card["color"] == "black"):
			strong += 1
	return clampi((strong + 1) / 2, 0, _local_cards)


func _choose_local_card() -> Dictionary:
	var led := CardDeck.led_color(_local_trick)
	var valid: Array[Dictionary] = []
	for card in _my_hand:
		if CardDeck.can_play(card, _my_hand, led):
			valid.append(card)
	if valid.is_empty():
		return {}
	var want_high := int(_local_tricks.get(local_id(), 0)) < int(_local_bids.get(local_id(), 0))
	valid.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		return _card_strength(a) > _card_strength(b) if want_high else _card_strength(a) < _card_strength(b))
	var card := valid[0]
	return { "card": card, "mode": "pirate" if card["type"] == CardDeck.TIGRESS and want_high else "escape" }


@rpc("any_peer", "call_remote", "reliable")
func _rpc_bid(bid: int) -> void:
	if not is_server() or _phase != Phase.BIDDING:
		return
	var id := get_sender_id()
	if not _active_ids.has(id) or _bids.has(id) or bid < 0 or bid > _round_cards:
		return
	_bids[id] = bid
	if _bids.size() >= _active_ids.size():
		_finish_bidding()
	else:
		_sync_state()


@rpc("any_peer", "call_remote", "reliable")
func _rpc_play(card: Dictionary, mode: String) -> void:
	if not is_server():
		return
	var id := get_sender_id()
	if id != _current_id:
		return
	if not card.has("id"):
		return
	_apply_card(id, card, mode)


@rpc("authority", "call_remote", "reliable")
func _rpc_hand(hand: Array) -> void:
	_my_hand.clear()
	for card in hand:
		_my_hand.append(card)
	_update_hud()


@rpc("authority", "call_remote", "reliable")
func _rpc_state(data: Dictionary) -> void:
	_apply_state(data)


func _sync_state() -> void:
	var data := _state_data()
	rpc_clients(&"_rpc_state", data)
	_apply_state(data)


func _state_data() -> Dictionary:
	return {
		"phase": int(_phase),
		"round": _round_index,
		"cards": _round_cards,
		"bids": _bids,
		"scores": _scores,
		"tricks": _tricks,
		"trick": _trick,
		"current": _current_id,
		"time": _phase_timer if _phase == Phase.BIDDING or _phase == Phase.ROUND_END else _turn_timer,
		"result": _last_result,
		"active": _active_ids,
	}


func _apply_state(data: Dictionary) -> void:
	_local_phase = int(data.get("phase", Phase.BIDDING))
	_local_round = int(data.get("round", 0))
	_local_cards = int(data.get("cards", 0))
	_local_bids = data.get("bids", {}).duplicate(true)
	_local_scores = data.get("scores", {}).duplicate(true)
	_local_tricks = data.get("tricks", {}).duplicate(true)
	var local_trick: Array[Dictionary] = []
	local_trick.assign(data.get("trick", []))
	_local_trick = local_trick
	_local_current = int(data.get("current", -1))
	_local_timer = float(data.get("time", 0.0))
	_local_last_result = str(data.get("result", ""))
	_update_hud()
	_update_card_visuals()


func _build_ship() -> void:
	var sea := MeshInstance3D.new()
	var sea_mesh := CylinderMesh.new()
	sea_mesh.top_radius = 30.0
	sea_mesh.bottom_radius = 30.0
	sea_mesh.height = 0.2
	sea_mesh.radial_segments = 48
	sea.mesh = sea_mesh
	sea.position.y = -0.5
	sea.material_override = SurfaceMaterial.make(Color(0.03, 0.17, 0.22), SurfaceMaterial.Kind.STONE)
	add_child(sea)

	var deck := MeshInstance3D.new()
	var deck_mesh := CylinderMesh.new()
	deck_mesh.top_radius = 7.2
	deck_mesh.bottom_radius = 7.2
	deck_mesh.height = 0.45
	deck_mesh.radial_segments = 32
	deck.mesh = deck_mesh
	deck.position.y = -0.2
	deck.material_override = SurfaceMaterial.make(Color(0.38, 0.22, 0.11), SurfaceMaterial.Kind.WOOD)
	add_child(deck)

	var table := MeshInstance3D.new()
	var table_mesh := CylinderMesh.new()
	table_mesh.top_radius = 2.35
	table_mesh.bottom_radius = 2.35
	table_mesh.height = 0.28
	table_mesh.radial_segments = 32
	table.mesh = table_mesh
	table.position.y = 0.9
	table.material_override = SurfaceMaterial.make(Color(0.48, 0.27, 0.12), SurfaceMaterial.Kind.WOOD)
	add_child(table)

	var pedestal := MeshInstance3D.new()
	var pedestal_mesh := CylinderMesh.new()
	pedestal_mesh.top_radius = 0.55
	pedestal_mesh.bottom_radius = 0.85
	pedestal_mesh.height = 0.85
	pedestal.mesh = pedestal_mesh
	pedestal.position.y = 0.35
	pedestal.material_override = SurfaceMaterial.make(Color(0.32, 0.18, 0.08), SurfaceMaterial.Kind.WOOD)
	add_child(pedestal)

	for i in 12:
		var angle := TAU * i / 12.0
		var rail := MeshInstance3D.new()
		var rail_mesh := CylinderMesh.new()
		rail_mesh.top_radius = 0.08
		rail_mesh.bottom_radius = 0.08
		rail_mesh.height = 0.8
		rail.mesh = rail_mesh
		rail.position = Vector3(cos(angle) * 6.8, 0.35, sin(angle) * 6.8)
		rail.material_override = SurfaceMaterial.make(Color(0.31, 0.17, 0.08), SurfaceMaterial.Kind.WOOD)
		add_child(rail)

	_card_root = Node3D.new()
	_card_root.position.y = 1.08
	add_child(_card_root)


func _add_npcs() -> void:
	while _all_ids.size() < 4:
		var id := -(100 + _npc_ids.size())
		_npc_ids.append(id)
		_all_ids.append(id)
	_active_ids.assign(_all_ids)


func _add_characters() -> void:
	var radius := 4.15
	for i in _all_ids.size():
		var id: int = _all_ids[i]
		var character: Character = CharacterScene.instantiate()
		add_child(character)
		character.setup_for_player(id)
		if id in _npc_ids:
			var npc_index := _npc_ids.find(id)
			character.set_display_name(NPC_NAMES[npc_index])
			character.set_color(NPC_COLORS[npc_index])
		var angle := TAU * i / _all_ids.size()
		character.position = Vector3(cos(angle) * radius, 0.0, sin(angle) * radius)
		var toward := -character.position.normalized()
		character.rotation.y = atan2(-toward.x, -toward.z)
		character.anim = "sit"
		_characters[id] = character


func _build_hud() -> void:
	_hud = CanvasLayer.new()
	add_child(_hud)
	var root := Control.new()
	root.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	_hud.add_child(root)

	var top := VBoxContainer.new()
	top.position = Vector2(24, 54)
	top.size = Vector2(720, 180)
	root.add_child(top)
	_status_label = Label.new()
	_status_label.add_theme_font_size_override("font_size", 26)
	_status_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_status_label.add_theme_constant_override("outline_size", 8)
	top.add_child(_status_label)
	_score_label = Label.new()
	_score_label.add_theme_font_size_override("font_size", 18)
	_score_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_score_label.add_theme_constant_override("outline_size", 5)
	top.add_child(_score_label)

	var bottom := VBoxContainer.new()
	bottom.anchor_left = 0.5
	bottom.anchor_right = 0.5
	bottom.anchor_top = 1.0
	bottom.anchor_bottom = 1.0
	bottom.position = Vector2(-420, -215)
	bottom.size = Vector2(840, 195)
	root.add_child(bottom)
	_bid_box = HBoxContainer.new()
	_bid_box.alignment = BoxContainer.ALIGNMENT_CENTER
	bottom.add_child(_bid_box)
	_card_box = HBoxContainer.new()
	_card_box.alignment = BoxContainer.ALIGNMENT_CENTER
	bottom.add_child(_card_box)
	_tigress_box = HBoxContainer.new()
	_tigress_box.alignment = BoxContainer.ALIGNMENT_CENTER
	bottom.add_child(_tigress_box)
	var pirate := Button.new()
	pirate.text = "Als Pirat"
	pirate.pressed.connect(func() -> void: _play_tigress("pirate"))
	_tigress_box.add_child(pirate)
	var escape := Button.new()
	escape.text = "Als Flucht"
	escape.pressed.connect(func() -> void: _play_tigress("escape"))
	_tigress_box.add_child(escape)


func _update_hud() -> void:
	if _status_label == null:
		return
	var phase_text := ""
	match _local_phase:
		Phase.BIDDING:
			phase_text = "Runde %d – Ansagen: %.0f s" % [_local_round, _local_timer]
		Phase.PLAYING:
			phase_text = "Runde %d – %s ist dran: %.0f s" % [
				_local_round, _display_name(_local_current), _local_timer]
		Phase.ROUND_END:
			phase_text = "Runde %d beendet – nächstes Spiel: %.0f s" % [_local_round, _local_timer]
		Phase.DONE:
			phase_text = "Skull King beendet"
	_status_label.text = "%s\n%s" % [phase_text, _local_last_result]

	var score_parts: Array[String] = []
	for id in _all_ids:
		var bid_str := str(_local_bids[id]) if _local_bids.has(id) else "?"
		var trick_val := int(_local_tricks.get(id, 0))
		score_parts.append("%s: %d (%d/%s)" % [
			_display_name(id), int(_local_scores.get(id, 0)), trick_val, bid_str])
	_score_label.text = "Stand – " + " | ".join(score_parts)
	_update_bid_buttons()
	_update_card_buttons()
	_bid_box.visible = is_participant()
	_card_box.visible = is_participant()
	_tigress_box.visible = is_participant() and not _tigress_pending.is_empty()


func _update_bid_buttons() -> void:
	if _bid_box == null:
		return
	if _bid_box.get_child_count() != _local_cards + 1:
		for child in _bid_box.get_children():
			_bid_box.remove_child(child)
			child.queue_free()
		for bid in range(_local_cards + 1):
			var button := Button.new()
			button.text = str(bid)
			button.custom_minimum_size = Vector2(48, 44)
			button.pressed.connect(func() -> void: rpc_server(&"_rpc_bid", bid))
			_bid_box.add_child(button)
	var enabled := _local_phase == Phase.BIDDING and not _local_bids.has(local_id())
	for button in _bid_box.get_children():
		button.disabled = not enabled


func _update_card_buttons() -> void:
	if _card_box == null:
		return
	if _card_box.get_child_count() != _my_hand.size():
		for child in _card_box.get_children():
			_card_box.remove_child(child)
			child.queue_free()
		for card in _my_hand:
			var button := _make_card_button(card)
			button.pressed.connect(func() -> void: _request_card(card))
			_card_box.add_child(button)
	var led := CardDeck.led_color(_local_trick)
	var i := 0
	for card in _my_hand:
		var button: Button = _card_box.get_child(i)
		var playable := CardDeck.can_play(card, _my_hand, led)
		var active := _local_phase == Phase.PLAYING and _local_current == local_id()
		button.disabled = not active or not playable
		_set_card_button_state(button, card, active, playable, _local_phase == Phase.BIDDING)
		i += 1


func _make_card_button(card: Dictionary) -> Button:
	var button := Button.new()
	button.custom_minimum_size = Vector2(104, 146)
	button.tooltip_text = CardDeck.card_name(card)
	button.add_theme_color_override("font_color", Color.WHITE)
	button.add_theme_color_override("font_hover_color", Color.WHITE)
	button.add_theme_color_override("font_pressed_color", Color.WHITE)
	button.add_theme_color_override("font_disabled_color", Color(0.48, 0.48, 0.48))
	var palette := _card_palette(card)
	for state in ["normal", "hover", "pressed", "disabled"]:
		var background: Color = palette["background"]
		var border: Color = palette["border"]
		var width := 3
		if state == "hover":
			background = background.lightened(0.10)
			border = border.lightened(0.18)
			width = 4
		elif state == "pressed":
			background = background.darkened(0.10)
		elif state == "disabled":
			background = background.darkened(0.38)
			border = border.darkened(0.35)
			width = 2
		button.add_theme_stylebox_override(state, _card_style(background, border, width))

	var corner := CardDeck.card_name(card).split(" ")[0]
	if card["type"] == "number":
		corner = str(card["value"])
	elif card["type"] == CardDeck.TIGRESS:
		corner = "T"
	elif card["type"] == CardDeck.PARROT_ECHO:
		corner = "E"
	else:
		corner = str(card["type"]).left(2).to_upper()
	var top := _card_label(corner, 20, HORIZONTAL_ALIGNMENT_LEFT)
	top.position = Vector2(10, 6)
	button.add_child(top)
	var bottom := _card_label(corner, 20, HORIZONTAL_ALIGNMENT_RIGHT)
	bottom.position = Vector2(-32, 116)
	bottom.rotation = PI
	button.add_child(bottom)
	var symbol := _card_label(palette["symbol"], 34, HORIZONTAL_ALIGNMENT_CENTER)
	symbol.position = Vector2(8, 39)
	symbol.size = Vector2(88, 50)
	button.add_child(symbol)
	var name_label := _card_label(CardDeck.card_name(card), 13, HORIZONTAL_ALIGNMENT_CENTER)
	name_label.position = Vector2(8, 108)
	name_label.size = Vector2(88, 30)
	name_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	button.add_child(name_label)
	button.mouse_entered.connect(func() -> void: _on_card_hover(button, true))
	button.mouse_exited.connect(func() -> void: _on_card_hover(button, false))
	return button


func _card_label(text: String, font_size: int, alignment: HorizontalAlignment) -> Label:
	var label := Label.new()
	label.text = text
	label.horizontal_alignment = alignment
	label.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	label.add_theme_font_size_override("font_size", font_size)
	label.add_theme_color_override("font_outline_color", Color.BLACK)
	label.add_theme_constant_override("outline_size", 4)
	label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return label


func _card_style(background: Color, border: Color, width: int) -> StyleBoxFlat:
	var style := StyleBoxFlat.new()
	style.bg_color = background
	style.border_color = border
	style.set_border_width_all(width)
	style.set_corner_radius_all(9)
	style.set_content_margin_all(4)
	return style


func _card_palette(card: Dictionary) -> Dictionary:
	var type: String = card.get("type", "")
	match type:
		"number":
			var color: String = card.get("color", "")
			var background := CardDeck.card_color(card)
			return {
				"background": background,
				"border": Color.WHITE if color != "black" else Color(0.72, 0.64, 0.42),
				"symbol": str(card.get("value", "")),
			}
		CardDeck.ESCAPE:
			return { "background": Color(0.35, 0.62, 0.73), "border": Color(0.82, 0.94, 1.0), "symbol": "FL" }
		CardDeck.PIRATE:
			return { "background": Color(0.40, 0.12, 0.10), "border": Color(1.0, 0.58, 0.20), "symbol": "P" }
		CardDeck.TIGRESS:
			return { "background": Color(0.73, 0.38, 0.10), "border": Color(1.0, 0.78, 0.20), "symbol": "T" }
		CardDeck.MERMAID:
			return { "background": Color(0.10, 0.44, 0.52), "border": Color(0.38, 0.92, 0.88), "symbol": "M" }
		CardDeck.SKULL_KING:
			return { "background": Color(0.10, 0.10, 0.12), "border": Color(0.95, 0.68, 0.18), "symbol": "SK" }
		CardDeck.KRAKEN:
			return { "background": Color(0.12, 0.18, 0.34), "border": Color(0.39, 0.57, 0.95), "symbol": "K" }
		CardDeck.WHITE_WHALE:
			return { "background": Color(0.58, 0.70, 0.76), "border": Color(0.95, 0.98, 1.0), "symbol": "W" }
		CardDeck.MUTINY:
			return { "background": Color(0.48, 0.20, 0.11), "border": Color(0.95, 0.40, 0.20), "symbol": "ME" }
		CardDeck.PARROT_ECHO:
			return { "background": Color(0.18, 0.48, 0.25), "border": Color(0.91, 0.74, 0.18), "symbol": "E" }
		CardDeck.POWDER_KEG:
			return { "background": Color(0.25, 0.20, 0.14), "border": Color(0.98, 0.50, 0.10), "symbol": "X" }
	return { "background": Color(0.82, 0.69, 0.48), "border": Color.WHITE, "symbol": "?" }


func _set_card_button_state(
		button: Button, card: Dictionary, active: bool, playable: bool, bidding: bool) -> void:
	var offset := 0.0
	if bidding:
		var palette := _card_palette(card)
		button.add_theme_stylebox_override("disabled",
			_card_style(palette["background"], palette["border"], 3))
	elif not active or not playable:
		offset = 8.0
	elif button.is_hovered():
		offset = -10.0
	button.position.y = offset


func _on_card_hover(button: Button, hovered: bool) -> void:
	if button.disabled:
		return
	button.position.y = -10.0 if hovered else 0.0


func _request_card(card: Dictionary) -> void:
	if card["type"] == CardDeck.TIGRESS:
		_tigress_pending = card
		_update_hud()
		return
	rpc_server(&"_rpc_play", card, "")


func _play_tigress(mode: String) -> void:
	if _tigress_pending.is_empty():
		return
	var card: Dictionary = _tigress_pending
	_tigress_pending.clear()
	rpc_server(&"_rpc_play", card, mode)


func _update_card_visuals() -> void:
	if _card_root == null:
		return
	var expected: Dictionary = {}
	for i in _local_trick.size():
		var entry: Dictionary = _local_trick[i]
		var card: Dictionary = entry["effective"]
		expected[entry["id"]] = true
		var visual: Node3D = _card_visuals.get(entry["id"])
		if visual == null:
			visual = _make_card_visual(card)
			_card_root.add_child(visual)
			_card_visuals[entry["id"]] = visual
		var angle := TAU * i / maxf(1.0, float(_local_trick.size()))
		visual.position = Vector3(cos(angle) * 0.72, 0.08, sin(angle) * 0.72)
		visual.rotation.y = -angle
	for id in _card_visuals.keys():
		if not expected.has(id):
			_card_visuals[id].queue_free()
			_card_visuals.erase(id)


func _make_card_visual(card: Dictionary) -> Node3D:
	var root := Node3D.new()
	var mesh_instance := MeshInstance3D.new()
	var mesh := BoxMesh.new()
	mesh.size = Vector3(0.78, 0.04, 1.08)
	mesh_instance.mesh = mesh
	mesh_instance.material_override = SurfaceMaterial.make(
		CardDeck.card_color(card), SurfaceMaterial.Kind.PLASTER)
	root.add_child(mesh_instance)
	var label := Label3D.new()
	label.text = CardDeck.card_name(card)
	label.font_size = 32
	label.pixel_size = 0.0022
	label.position.y = 0.03
	label.rotation.x = -PI / 2.0
	label.modulate = Color.WHITE if card.get("color", "") != "black" else Color(0.9, 0.9, 0.9)
	label.outline_size = 8
	label.outline_modulate = Color.BLACK
	root.add_child(label)
	return root


func _display_name(id: int) -> String:
	if id in _npc_ids:
		return NPC_NAMES[_npc_ids.find(id)]
	return get_player_name(id)


func _position_camera() -> void:
	var angle := 0.0
	var local_index := _all_ids.find(local_id())
	if local_index >= 0:
		angle = TAU * local_index / _all_ids.size()
	var outward := Vector3(cos(angle), 0.0, sin(angle))
	_camera = $Camera
	_camera.position = Vector3(0.0, 1.0, 0.0) + outward * 8.5 + Vector3.UP * 5.5
	_camera.look_at(Vector3(0.0, 1.0, 0.0), Vector3.UP)
