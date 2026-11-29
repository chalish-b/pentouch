from krita import Krita

from .bridge import TabletBridgeExtension

Krita.instance().addExtension(TabletBridgeExtension(Krita.instance()))
