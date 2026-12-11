import json,sys,tempfile
from pathlib import Path
from types import SimpleNamespace
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
from claude_control import Controller

FIXTURE=json.loads((Path(__file__).resolve().parent/'fixtures'/'claude-model-switch.json').read_text(encoding='utf-8'))
NAMES=['Opus 5.5','Fable 5.2','Sonnet 5.5','Haiku 5.5']
ITEM={'id':'local_test','title':'测试对话'}

def copy(spec):return json.loads(json.dumps(spec))

class Node:
    """One control of a recorded tree, with the UI Automation members claude_control reads."""
    def __init__(self,spec,parent=None):
        self.spec=spec;self.parent=parent;self.calls=[];self.on_press=None;self.expanded=spec.get('expand')
        self.ControlTypeName=spec['type'];self.Name=spec.get('name','');self.ClassName=spec.get('class','')
        self.IsEnabled=spec.get('enabled',True);self.IsOffscreen=spec.get('offscreen',False)
        self.children=[Node(c,self) for c in spec.get('children',[])]
    def GetParentControl(self):return self.parent
    def walk(self,depth=0):
        for c in self.children:
            yield c,depth+1
            yield from c.walk(depth+1)
    def press(self,how):
        self.calls.append(how)
        if self.on_press:self.on_press(self)
        return True
    def GetInvokePattern(self):
        return SimpleNamespace(Invoke=lambda:self.press('Invoke')) if self.ControlTypeName=='ButtonControl' and self.expanded is None else None
    def GetSelectionItemPattern(self):
        if 'selected' not in self.spec:return None
        return SimpleNamespace(IsSelected=self.spec['selected'],Select=lambda:self.press('Select'))
    def GetTogglePattern(self):return None
    def GetLegacyIAccessiblePattern(self):return None
    def GetExpandCollapsePattern(self):
        if self.expanded is None:return None
        node=self
        class Pattern:
            @property
            def ExpandCollapseState(_):return node.expanded
            def Expand(_):node.expanded=1;return node.press('Expand')
            def Collapse(_):node.expanded=0;return node.press('Collapse')
        return Pattern()
    def Exists(self,*a):return True
    def MenuControl(self,searchDepth=0,Name=None):return Lazy(self,'MenuControl',Name)
    def WindowControl(self,searchDepth=0,Name=None):return Lazy(self,'WindowControl',Name)
    def show(self,spec):
        """The page now draws spec's children in place of what it drew."""
        self.children=[Node(c,self) for c in spec.get('children',[])]
    def first(self,name):return next(c for c,_ in self.walk() if c.Name==name)

class Lazy:
    """What root.MenuControl(...) gives in uiautomation: looked for again on each use."""
    def __init__(self,root,kind,name):self.root,self.kind,self.name=root,kind,name
    def node(self):
        return next((c for c,_ in self.root.walk() if c.ControlTypeName==self.kind and (self.name is None or c.Name==self.name) and not c.IsOffscreen),None)
    def Exists(self,*a):return self.node() is not None
    def __getattr__(self,key):
        found=self.node()
        if found is None:raise LookupError(self.kind)
        return getattr(found,key)

def find(scope,kind,name=None):
    scope=scope.node() if isinstance(scope,Lazy) else scope
    return [c for c,_ in scope.walk() if c.ControlTypeName==kind and (name is None or c.Name==name)]

class Desktop:
    def __init__(self,root):self.root=root;self.lines=[]
    def run(self,fn,*args,**kwargs):return fn(*args)
    def _claude_where(self,ctrl):return (False,None)
    def _find(self,scope,kind,name=None):return find(scope,kind,name)
    def log(self,line):self.lines.append(line)
    def _claude_root(self):return 1,self.root
    def _claude_title(self,root):return '测试对话'
    def _claude_dock(self,root):return None
    def _claude_show(self,hwnd):pass
    auto=SimpleNamespace(WalkControl=lambda node,maxDepth=40:((x,d) for x,d in (node.node() if isinstance(node,Lazy) else node).walk() if d<=maxDepth))

def limit_spec():return copy(FIXTURE['limit_page']['tree'])
def after_spec():
    spec=limit_spec()
    def rename(n):
        if n.get('name','').startswith('Model: '):n['name']=FIXTURE['after_label'];n.pop('children',None)
        for c in n.get('children',[]):rename(c)
    rename(spec);return spec
def box_spec(text=None,button='Switch model',boxes=1):
    """The page while Claude's box shows: the box alone, the rest hidden from UI Automation."""
    spec=limit_spec();box=copy(FIXTURE['box']['tree'])
    if text is not None:box['children'][1]['name']=text
    box['children'][4]['name']=button;box['children'][4]['children'][0]['name']=button
    spec['children']=[copy(box) for _ in range(boxes)]
    return spec

def page(spec):
    """(controller, window root, page) for a window showing spec; the controller's _document answers with it."""
    root=Node({'type':'WindowControl','name':'Claude','children':[spec]});doc=root.children[0]
    c=Controller(Desktop(root));c.catalog_path=Path(tempfile.mkdtemp())/'c.json';c._save_catalogs=lambda:None
    c._document=lambda item,*a:(1,root,doc)
    return c,root,doc

import unittest
from unittest.mock import Mock,patch
import chats
from claude_control import SWITCH_CONFIRMED_TEXT,signature

class ModelSwitchTests(unittest.TestCase):
    def test_limit_page_menu(self):
        c,root,doc=page(limit_spec())
        trigger=doc.first('Model: Fable 5.2 Max')
        trigger.on_press=lambda _:root.children.append(Node(FIXTURE['menu']['tree'],root))
        options=c._menu(ITEM,'model')
        self.assertEqual([(v['name'],v['selected']) for _,v in options],[(n,n=='Fable 5.2') for n in NAMES])
        self.assertEqual(trigger.calls,['Expand'])
        self.assertEqual(c.desktop.lines,[])

    def check_confirmation(self,text=None):
        c,root,doc=page(box_spec(text))
        switch=doc.first('Switch model')
        cancel=doc.first('Cancel')
        switch.on_press=lambda _:doc.show(after_spec())
        self.assertTrue(c._confirm_model_switch(ITEM,NAMES[0],NAMES))
        self.assertEqual(switch.calls,['Invoke'])
        self.assertEqual(cancel.calls,[])
        self.assertIn('已点「Switch model」',c.desktop.lines[-1])

    def test_confirm_switch(self):
        self.check_confirmation()

    def test_generic_description(self):
        self.check_confirmation('Claude will re-read the whole session on your next message, which uses more of your usage.')

    def test_context_suffix(self):
        self.check_confirmation('Opus 5.5 (1M context) will re-read the whole session on your next message, which uses more of your usage.')

    def test_other_conversation(self):
        c,root,doc=page(box_spec())
        c._document=Mock(side_effect=chats.ChatError('电脑上显示的不是此 Claude 会话；请点击「电脑上打开」'))
        with self.assertRaisesRegex(chats.ChatError,'不是此 Claude 会话'):
            c._confirm_model_switch(ITEM,NAMES[0],NAMES)
        self.assertEqual(doc.first('Switch model').calls,[])
        self.assertEqual(len(c.desktop.lines),1)
        self.assertIn('手机切到「Opus 5.5」没成',c.desktop.lines[0])

    def test_two_boxes(self):
        c,root,doc=page(box_spec(boxes=2))
        with self.assertRaisesRegex(chats.ChatError,'2 个「Switch model」按钮'):
            c._confirm_model_switch(ITEM,NAMES[0],NAMES)
        self.assertEqual([b.calls for b in find(root,'ButtonControl','Switch model')],[[],[]])
        self.assertIn('框：Switch model?',c.desktop.lines[-1])

    def check_mismatch(self,text,reason):
        c,root,doc=page(box_spec(text))
        with self.assertRaisesRegex(chats.ChatError,reason):
            c._confirm_model_switch(ITEM,NAMES[0],NAMES)
        self.assertEqual(doc.first('Switch model').calls,[])

    def test_wrong_reread_model(self):
        self.check_mismatch('Sonnet 5.5 will re-read the whole session on your next message, which uses more of your usage.','对不上')

    def test_similar_button_name(self):
        c,root,doc=page(box_spec(button='Switch models'))
        with patch('claude_control.SWITCH_CONFIRM_WAIT',.3):
            self.assertFalse(c._confirm_model_switch(ITEM,NAMES[0],NAMES))
        self.assertEqual(doc.first('Switch models').calls,[])
        self.assertEqual(c.desktop.lines,[])

    def test_cold_cache(self):
        c,root,doc=page(after_spec())
        self.assertFalse(c._confirm_model_switch(ITEM,NAMES[0],NAMES))
        self.assertFalse(any(b.calls for b,_ in root.walk()))
        self.assertEqual(c.desktop.lines,[])

    def test_choose_confirms_before_dismissing(self):
        c,root,doc=page(limit_spec())
        radio=Node({'type':'RadioButtonControl','name':NAMES[0],'selected':False})
        switches=[]
        def select(_):
            doc.show(box_spec())
            switch=doc.first('Switch model')
            switches.append(switch)
            switch.on_press=lambda _:doc.show(after_spec())
        radio.on_press=select
        c._menu=lambda *a:[(radio,radio.spec)]
        c._dismiss_popup=lambda *a:self.assertEqual(switches[0].calls,['Invoke'])
        c._read=lambda _: {'model_label':NAMES[0]}
        tid=ITEM['id']
        token=c._ticket(tid,'model',radio.spec,signature([{},[NAMES[0]]]))
        with patch('claude_control.chats.find',return_value=ITEM),patch('claude_control.settings',return_value={}):
            self.assertEqual(c.choose(tid,token)['text'],SWITCH_CONFIRMED_TEXT)
        self.assertEqual(radio.calls,['Select'])
        self.assertEqual(switches[0].calls,['Invoke'])

    def test_menu_blocked_by_box(self):
        c,root,doc=page(box_spec())
        with patch('claude_control.MENU_WAIT',0),self.assertRaises(chats.ChatError) as err:
            c._menu(ITEM,'model')
        self.assertEqual(str(err.exception),'电脑上的 Claude 正开着换模型确认框，请先在电脑上处理')
        for part in ('打开模型菜单没成','框：Switch model?','按钮：Cancel、Switch model'):
            self.assertIn(part,c.desktop.lines[-1])

    def test_empty_page(self):
        c,root,doc=page({'type':'DocumentControl','name':'测试对话 - Claude Code'})
        with patch('claude_control.MENU_WAIT',0),self.assertRaises(chats.ChatError) as err:
            c._menu(ITEM,'model')
        self.assertEqual(str(err.exception),'没有找到唯一可用的 Claude 设置按钮')
        self.assertIn('框：无',c.desktop.lines[-1])

    def test_opened_page_wait(self):
        c,root,doc=page(box_spec())
        calls=[]
        def document(item,open_first=False):
            calls.append(open_first)
            if not open_first:raise chats.ChatError('未打开')
            return 1,root,doc
        c._document=document
        with patch('claude_control.MENU_WAIT',0),patch('claude_control.MENU_WAIT_OPENED',.3),self.assertRaises(chats.ChatError):
            c._menu(ITEM,'model')
        self.assertIn('等了 0.3 秒',c.desktop.lines[-1])
        self.assertEqual(calls,[False,True])

    def test_wrong_model_in_other_wording(self):
        self.check_mismatch('Sonnet 5.5 is a different model.','没提手机上选的「Opus 5.5」')

    def test_verify_failure_logged(self):
        c,root,doc=page(limit_spec())
        c.menu=lambda *a:{'items':[{'name':NAMES[0],'token':'test'}]}
        c.state=lambda *a:{'model_label':NAMES[1]}
        c.choose=lambda *a:{'state':c.state()}
        with patch('claude_control.chats.find',return_value=ITEM),patch('claude_control.settings',return_value={}),patch('claude_control.SWITCH_VERIFY_WAIT',0):
            with self.assertRaisesRegex(chats.ChatError,'^模型切换尚未核对，请查看桌面：'):
                c.select_setting(ITEM['id'],'model',NAMES[0])
        self.assertIn('手机切到「Opus 5.5」没成',c.desktop.lines[-1])
        self.assertIn('电脑上还是「Fable 5.2」',c.desktop.lines[-1])
