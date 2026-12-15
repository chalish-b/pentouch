from krita import Krita

from .bridge import PenTouchExtension

Krita.instance().addExtension(PenTouchExtension(Krita.instance()))
