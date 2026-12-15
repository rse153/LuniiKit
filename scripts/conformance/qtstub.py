# Minimal PySide6 stand-in so Lunii.QT's API modules import without Qt.
import sys, types
class _Sig:
    def __init__(self,*a): pass
    def __get__(self, obj, t=None): return self
    def emit(self,*a):
        if len(a)==2 and isinstance(a[0],int) and a[0]>=30: print("LOG",a[0],a[1], file=sys.stderr)
class QObject:
    def __init__(self,*a,**k): pass
class QCoreApplication:
    @staticmethod
    def translate(ctx, s): return s
class QFile:
    ReadOnly=1; Text=2
    def __init__(self,*a): pass
    def open(self,*a): return False
qtcore=types.ModuleType("PySide6.QtCore")
qtcore.QObject=QObject; qtcore.Signal=_Sig; qtcore.QCoreApplication=QCoreApplication; qtcore.QFile=QFile; qtcore.QTextStream=object
pyside=types.ModuleType("PySide6"); pyside.QtCore=qtcore
sys.modules["PySide6"]=pyside; sys.modules["PySide6.QtCore"]=qtcore
