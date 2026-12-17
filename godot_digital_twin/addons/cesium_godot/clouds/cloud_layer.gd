@tool
class_name CloudLayer
extends Resource
## A cloud layer of VolumetricClouds (its extra_layers): type, amount, base and top.
##
## Types: cumulus (heaped, the main layer's default look), stratocumulus (flat-based lumps and rolls), stratus
## (a grey sheet; with overcast, a uniform deck) and cirrus (a thin ice layer drawn as a sheet at `base`). The
## amount sets the coverage to its usual value; coverage can then be fine-tuned.

enum Type { CUMULUS, STRATOCUMULUS, STRATUS, CIRRUS }
## FEW 1-2 oktas, SCATTERED 3-4, BROKEN 5-7, OVERCAST 8 (METAR FEW / SCT / BKN / OVC).
enum Amount { FEW, SCATTERED, BROKEN, OVERCAST }

## Coverage of each amount on VolumetricClouds' coverage scale.
const AMOUNT_COVERAGE := [0.6, 0.72, 0.86, 1.0]

@export var type := Type.STRATOCUMULUS
## Sets coverage to the amount's usual value.
@export var amount := Amount.BROKEN:
	set(value):
		amount = value
		coverage = coverage_of(value)
## Coverage on VolumetricClouds' scale (0.6 few ... 1 overcast).
@export_range(0.0, 1.0) var coverage := 0.86
## Height of the cloud base and top (m above the ellipsoid). Cirrus: drawn at the base.
@export_range(-500.0, 20000.0, 10.0, "suffix:m") var base := 3000.0
@export_range(-500.0, 20000.0, 10.0, "suffix:m") var top := 4000.0
## Multiplier of the type's density (optical thickness).
@export_range(0.0, 4.0) var density := 1.0


static func coverage_of(value: Amount) -> float:
	return AMOUNT_COVERAGE[clampi(value, 0, AMOUNT_COVERAGE.size() - 1)]


static func make(layer_type: Type, layer_amount: Amount, layer_base: float, layer_top: float) -> CloudLayer:
	var layer := CloudLayer.new()
	layer.type = layer_type
	layer.amount = layer_amount
	layer.base = layer_base
	layer.top = layer_top
	return layer
