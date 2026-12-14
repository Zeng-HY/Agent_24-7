import json,sys,time,unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import chats
from claude_control import Controller,MODE_CHOICES,load_modes,signature,usage_from_label

class Desktop:
    def run(self,fn,*args,**kwargs):return fn(*args)
    def _claude_where(self,ctrl):return (False,None)  # 11-17: no side chat on the pages these tests draw

class Control:
    def __init__(self):self.calls=0
    def GetInvokePattern(self):return self
    def Invoke(self):self.calls+=1

class Tests(unittest.TestCase):
    def test_expand_only_buttons_and_no_duplicate_action_on_error(self):
        class Expand:
            ExpandCollapseState=0
            def Expand(self):self.ExpandCollapseState=1;return True
        pattern=Expand();button=SimpleNamespace(GetExpandCollapsePattern=lambda:pattern)
        Controller._expand(button,True);self.assertEqual(pattern.ExpandCollapseState,1)
        legacy=Control();legacy.DoDefaultAction=legacy.Invoke
        Controller._invoke(SimpleNamespace(GetInvokePattern=lambda:None,GetLegacyIAccessiblePattern=lambda:legacy))
        self.assertEqual(legacy.calls,1)
        class Broken:
            def Invoke(self):raise RuntimeError('response lost')
        with self.assertRaises(chats.ChatError):Controller._invoke(SimpleNamespace(GetInvokePattern=lambda:Broken(),GetLegacyIAccessiblePattern=lambda:legacy))
        self.assertEqual(legacy.calls,1)
    def test_a_control_drawn_anew_is_read_again_and_told_in_words(self):
        # 10-14: after a switch to Sonnet the phone showed "(-2147220991, '事件无法调用任何订户', …)" on 刷新桌面目录
        import tempfile
        from claude_control import COMError,GONE,plain_error
        gone=lambda:COMError(GONE,'事件无法调用任何订户',(None,None,None,0,None))
        c=Controller(Desktop());c.catalog_path=Path(tempfile.mkdtemp())/'catalogs.json';calls=[]
        def flaky():
            calls.append(1)
            if len(calls)==1:raise gone()
            return 'read'
        self.assertEqual(c._again(flaky),'read');self.assertEqual(len(calls),2)
        self.assertEqual(plain_error(gone()),'电脑上的 Claude 界面正好在重画，这次没读到，请再试一次')
        self.assertEqual(plain_error(chats.ChatError('原样')),'原样')
        tries={'model':0,'effort':0}
        def menu(item,kind):
            tries[kind]=tries.get(kind,0)+1
            if kind=='model' and tries['model']==1:raise gone()  # once: read again
            if kind=='effort':raise gone()                        # every time: said in words
            return [(None,{'name':'Sonnet 5.5','type':'MenuItemControl','selected':True})] if kind=='model' else []
        c._menu=menu;c._dismiss_popup=lambda *a:None
        with patch('claude_control.chats.find',return_value={'id':'s','title':'t'}),patch('claude_control.settings',return_value={'model':'claude-sonnet-5-5'}):
            result=c.catalog('s',fresh=True)
        self.assertEqual([v['name'] for v in result['model']],['Sonnet 5.5'])
        self.assertEqual((result['effort'],result['effort_reason']),([],'电脑上的 Claude 界面正好在重画，这次没读到，请再试一次'))
        self.assertEqual((tries['model'],tries['effort']),(2,2))  # each read once more after the first failure
    def test_a_popup_that_closes_while_looked_at_gets_no_escape(self):
        from claude_control import COMError,GONE
        class Vanishing:
            def Exists(self,*a):raise COMError(GONE,'事件无法调用任何订户',(None,None,None,0,None))
        root=SimpleNamespace(MenuControl=lambda **kw:Vanishing(),WindowControl=lambda **kw:Vanishing())
        c=Controller(Desktop());c._document=lambda item,*a:(1,root,None)
        with patch('claude_control.winctl.press',side_effect=AssertionError('no Escape into the composer')):
            self.assertIsNone(c._dismiss_popup({'id':'s'}))
    def test_without_refresh_the_desktop_menus_stay_shut(self):
        # 12-07 (user: 「不要用桌面端，因为桌面端肯定是最后的办法」): only 刷新 may open Claude's menus on the PC
        import tempfile
        from claude_control import model_name_from_id
        c=Controller(Desktop());c.catalog_path=Path(tempfile.mkdtemp())/'c.json';c._save_catalogs=lambda:None
        def no_menu(*a):raise AssertionError('a desktop menu was opened')
        c._menu=no_menu;c._dismiss_popup=no_menu
        opus={'model_id':'claude-opus-5-5','updated_at':1,'model':[{'name':'Opus 5.5','type':'MenuItemControl','selected':True},
              {'name':'Sonnet 5.5','type':'MenuItemControl','selected':False}],'effort':[{'name':'Max','selected':True}],'fast':[]}
        with patch('claude_control.chats.find',return_value={'id':'s2','title':'t'}),patch('claude_control.settings',return_value={'model':'claude-sonnet-5-5'}):
            c.catalogs={}
            bare=c.catalog('s2')
            c.catalogs={'s1':opus}
            other=c.catalog('s2')
            c.catalogs={'s1':opus,'s3':{**opus,'model_id':'claude-sonnet-5-5'}}
            same=c.catalog('s2')
            c.catalogs={'s2':{**opus,'model_id':'claude-sonnet-5-5'}}
            own=c.catalog('s2')
        # nothing read on this PC yet: only the model the session records, named as the menu names it
        self.assertEqual(bare['model'],[{'name':'Sonnet 5.5','type':'MenuItemControl','selected':True}])
        self.assertTrue(bare['model_reason'] and bare['borrowed'] and bare['cached'])
        # another model's list: its rows, this session's model ticked, its efforts left for 刷新
        self.assertEqual([(v['name'],v['selected']) for v in other['model']],[('Opus 5.5',False),('Sonnet 5.5',True)])
        self.assertEqual((other['effort'],other['fast'],other['model_id']),([],[],'claude-sonnet-5-5'))
        self.assertTrue(other['effort_reason'])
        self.assertTrue(opus['model'][0]['selected'])  # the kept list itself is not changed
        # a list on the same model, and the session's own list, are used as before
        self.assertTrue(same['borrowed'] and same['effort'][0]['selected'] is False)
        self.assertTrue(own['cached'] and 'borrowed' not in own and own['effort'][0]['selected'])
        self.assertEqual((model_name_from_id('claude-fable-5-2'),model_name_from_id('claude-opus-5'),model_name_from_id('x')),
                         ('Fable 5.2','Opus 5','x'))
    def test_new_conversation_options_from_the_menus_kept(self):
        # 10-14: steps whose name was never read on a model take the name another model gave the same step
        import tempfile
        c=Controller(Desktop());c.catalog_path=Path(tempfile.mkdtemp())/'c.json'
        c.catalogs={'labels:claude-opus-5-5:(0.0, 5.0, 1.0)':{'0':'Low','1':'Medium (Recommended)','2':'High','3':'Extra','4':'Max','5':'Ultracode'},
                    'labels:claude-sonnet-5-5:(0.0, 5.0, 1.0)':{'4':'Max'},
                    's1':{'model_id':'claude-opus-5-5','model':[{'name':'Opus 5.5','selected':True},{'name':'Sonnet 5.5','selected':False},{'name':'Haiku 5.5','selected':False}]}}
        models=c.new_options()['models']
        self.assertEqual([m['id'] for m in models],['Opus 5.5','Sonnet 5.5','Haiku 5.5'])
        self.assertEqual((models[1]['model_id'],[e['label'] for e in models[1]['efforts']]),('claude-sonnet-5-5',['Low','Medium (Recommended)','High','Extra','Max','Ultracode']))
        c.catalogs={};self.assertEqual(c.new_options()['models'],[])
    def test_new_conversation_model_and_effort_are_set_or_nothing_is_sent(self):
        import tempfile
        c=Controller(Desktop());c.catalog_path=Path(tempfile.mkdtemp())/'c.json';c._new_page=lambda hwnd:(hwnd,'root','doc')
        # a session switched to Sonnet whose recorded id still says Opus must not make Sonnet's steps Opus's (10-14)
        c.catalogs={'s1':{'model_id':'claude-opus-5-5','model':[{'name':'Opus 5.5','selected':False},{'name':'Sonnet 5.5','selected':True}]}}
        clicked=[];c._invoke=clicked.append;c._dismiss_popup=lambda *a:None;c.desktop._value=lambda ctrl:'High'
        class Slider:
            Value=1.0
            def GetRangeValuePattern(self):return self
            def SetValue(self,v):self.Value=v;return True
        slider=Slider()
        def menu(item,kind,page):
            if kind=='model':return [('opus',{'name':'Opus 5.5','selected':True}),('sonnet',{'name':'Sonnet 5.5','selected':False})]
            return [(slider,{'name':'Effort','type':'SliderControl','selected':True,'range':{'min':0.0,'max':5.0,'step':1.0,'value':1.0}})]
        c._menu=menu;c._shows=lambda hwnd,name,seconds=4:name=='Model: Sonnet 5.5';c._buttons=lambda doc:[SimpleNamespace(Name='Effort: Medium')]
        c.apply_new(7,'Sonnet 5.5',2)
        self.assertEqual((clicked,slider.Value),(['sonnet'],2))
        self.assertEqual(c.catalogs['labels:claude-sonnet-5-5:(0.0, 5.0, 1.0)']['2'],'High')  # the step's name, learnt
        with self.assertRaises(chats.InputNotSubmitted):c.apply_new(7,'Fable 5.1',None)  # not in the menu
        c._shows=lambda *a,**k:False
        with self.assertRaises(chats.InputNotSubmitted):c.apply_new(7,'Sonnet 5.5',None)  # the page did not switch

    def test_new_permissions_use_observed_safe_modes_and_verify_the_button(self):
        import tempfile
        with tempfile.TemporaryDirectory() as tmp, patch("claude_control.DATA", Path(tmp)):
            c = Controller(Desktop())
            # Nothing read from the menu yet: the 12-04 menu (Auto, Manual, Plan), still checked on the page when picked.
            fallback = c.new_options()["permissions"]
            self.assertEqual([(o["value"], o["confirm"]) for o in fallback["options"]],
                             [("auto", True), ("manual", False), ("plan", False)])
            self.assertEqual(fallback["note"], "")
            names = ["Plan", "Manual", "Ask permissions", "Auto Recommended", "Bypass", "Skip all approvals"]
            c.modes = [{"name": name} for name in names]
            options = c.new_options()["permissions"]["options"]
            self.assertEqual([(o["value"], o["confirm"]) for o in options],
                             [("plan", False), ("manual", False), ("ask", False), ("auto", True)])
            c._new_page = lambda hwnd: (hwnd, "root", "doc")
            c._dismiss_popup = lambda *a: None
            c._menu = lambda *a: [(name, {"name": name, "selected": False}) for name in names]
            clicked = []
            c._invoke = clicked.append
            c._buttons = lambda doc: [SimpleNamespace(Name="Permissions: Auto")]
            c.apply_new(1, permission="auto")
            self.assertEqual(clicked, ["Auto Recommended"])
            with patch.object(c, "_shows", return_value=False), self.assertRaises(chats.InputNotSubmitted):
                c.apply_new(1, permission="plan")
            for value in ("bypass", "skip", "Bypass", "Skip all approvals"):
                with self.assertRaises(chats.InputNotSubmitted):
                    c.apply_new(1, permission=value)
            self.assertEqual(clicked, ["Auto Recommended", "Plan"])

    def test_combined_model_effort_and_preset_labels(self):
        from claude_control import model_label,effort_label
        self.assertEqual(model_label('Model: Opus 5.5 High'),'Opus 5.5')
        self.assertEqual(model_label('Opus 5.5 Preset'),'Opus 5.5')
        self.assertEqual(effort_label('Max 3.5× or more usage'),'Max')
        c=Controller(Desktop());c._new_page=lambda hwnd:(hwnd,'root','doc')
        c._buttons=lambda doc:[SimpleNamespace(Name='Model: Opus 5.5 High')]
        self.assertTrue(c._shows(1,'Model: Opus 5.5',seconds=0))
        self.assertFalse(c._shows(1,'Model: Sonnet 5.5',seconds=0))

    def test_new_numeric_effort_maps_to_current_named_menu_and_is_verified(self):
        c=Controller(Desktop());c._new_page=lambda hwnd:(hwnd,'root','doc')
        c._save_catalogs=lambda:None;c._dismiss_popup=lambda *a:None
        label=['High'];clicked=[]
        c._buttons=lambda doc:[SimpleNamespace(Name='Model: Opus 5.5 '+label[0])]
        c._menu=lambda *a:[('max',{'name':'Max 3.5× or more usage','selected':False}),('high',{'name':'High','selected':True})]
        def invoke(ctrl):clicked.append(ctrl);label[0]='Max'
        c._invoke=invoke
        c.apply_new(1,None,4)
        self.assertEqual(clicked,['max'])
        c._buttons=lambda doc:[SimpleNamespace(Name='Model: Haiku 5.5')]
        with self.assertRaises(chats.InputNotSubmitted):c.apply_new(1,None,4)
    def test_current_session_is_not_reopened(self):
        doc=SimpleNamespace(Exists=lambda *a:True)
        desk=Desktop();desk._claude_root=lambda:(1,SimpleNamespace(DocumentControl=lambda **kw:doc));desk._value=lambda _:'https://claude.ai/epitaxy/s'
        desk._claude_open=lambda *a:self.fail('same-session deep link must not be reopened')
        self.assertEqual(Controller(desk)._document({'id':'s','title':'same'},True)[0],1)
    def test_context_provenance(self):
        value=usage_from_label('Usage: Context 610k / 1M (61%), Weekly: 14%')
        self.assertEqual((value['used_tokens'],value['context_window'],value['percent']),(610000,1000000,61))
        self.assertIsNone(usage_from_label('Usage: Weekly 14%'))
        line={'type':'assistant','timestamp':'now','message':{'model':'actual-model','usage':{'input_tokens':2,'cache_read_input_tokens':200,'cache_creation_input_tokens':30,'output_tokens':9999}}}
        value=chats.parse_runtime('claude',[json.dumps(line).encode()])
        # 12-14 Q4: an unknown model falls back to the 200k window, so the share is known (and says where the window came from).
        self.assertEqual((value['used_tokens'],value['context_window'],value['percent'],value['window_source']),(232,200000,0,'default'))
    def test_context_card_of_the_session_panel(self):
        # 10-26, Claude's dframe window: the Usage button names the plan's weekly use, the context is a card of its own
        from claude_control import usage_from_context
        self.assertIsNone(usage_from_label('Usage: Weekly · all models: 48%, Resets Sat 3:00 PM'))
        card=['53% used','526k / 1M','Messages','420.9k','42.1%','System tools','25.4k','2.5%','Free space','471.3k','47.1%','470k until auto-compact']
        value=usage_from_context(card)
        self.assertEqual((value['used_tokens'],value['context_window'],value['percent'],value['context_state'],value['source']),(526000,1000000,53,'available','desktop'))
        value=usage_from_context(['495.7k / 1M'])  # no percentage shown: worked out
        self.assertEqual((value['used_tokens'],value['context_window'],value['percent']),(495700,1000000,49.6))
        value=usage_from_context(['43% used','37.4k tokens'])  # no window shown: none made up
        self.assertEqual((value['used_tokens'],value['context_window'],value['percent'],value['context_state']),(37400,None,43,'available'))
        value=usage_from_context(['1,234 tokens'])
        self.assertEqual((value['used_tokens'],value['percent'],value['context_state']),(1234,None,'partial'))
        self.assertEqual(usage_from_context(['<1% used','2.1k / 200k'])['percent'],1)
        for texts in ([],['Messages','420.9k','42.1%'],['0 / 0'],['1 / 2 questions']):self.assertIsNone(usage_from_context(texts),texts)
    def _reading(self,shown,card,transcript):
        """Controller._read_once on a page whose buttons are named shown and whose session panel's Context card holds
        card (None: the panel is closed; False: the PC shows another conversation)."""
        import tempfile
        c=Controller(Desktop());panel=SimpleNamespace(Name='Session details',GetParentControl=lambda:None)
        region=SimpleNamespace(Name='Context',GetParentControl=lambda:SimpleNamespace(Name='',GetParentControl=lambda:panel))
        def find(scope,kind,name=None):
            if kind=='ButtonControl':return [SimpleNamespace(Name=n,IsOffscreen=False,IsEnabled=True) for n in shown]
            if kind=='GroupControl' and name=='Context':return [] if card is None else [region]
            if kind=='TextControl' and scope is region:return [SimpleNamespace(Name=t) for t in card]
            return []
        def document(item):
            if card is False:raise chats.ChatError('电脑上显示的不是此 Claude 会话；请点击「电脑上打开」')
            return 1,'root','doc'
        c.desktop._find=find;c.desktop._claude_unminimize=lambda:None;c.desktop._claude_ask=lambda root,doc=None:None;c._document=document
        folder=Path(tempfile.mkdtemp());path=folder/'t.jsonl';path.write_text(json.dumps(transcript)+'\n',encoding='utf-8')
        recorded={'model':'claude-opus-5-5','effort':'high','mode':'auto','recorded_at':1}
        with patch('claude_control.settings',return_value=recorded),patch('claude_control.chats.conv_path',return_value=path),patch('claude_control.chats.summary',return_value={'status':'idle'}):
            return c._read_once({'id':'s','title':'t'})
    def test_runtime_has_the_recorded_model_and_effort_and_the_context_card(self):
        # 10-26: the phone's 会话状态 showed 数据不全 and 暂无 for the effort once the context label went away
        line={'type':'assistant','timestamp':'now','message':{'model':'claude-opus-5-5','usage':{'input_tokens':2,'cache_read_input_tokens':534000,'cache_creation_input_tokens':719}}}
        shown=['Auto','Model: Opus 5.5 High','Usage: Weekly · all models: 48%, Resets Sat 3:00 PM']
        state=self._reading(shown,['53% used','526k / 1M','Messages','420.9k','42.1%'],line)
        runtime=state['runtime']
        self.assertEqual((state['model_label'],state['effort_label']),('Opus 5.5','High'))
        self.assertEqual((runtime['model'],runtime['effort'],runtime['used_tokens'],runtime['context_window'],runtime['percent'],runtime['context_state'],runtime['source']),
                         ('claude-opus-5-5','high',526000,1000000,53,'available','desktop'))
        for card in (None,['Context'],False):  # panel closed, card folded, another conversation on the PC
            runtime=self._reading(shown,card,line)['runtime']
            self.assertEqual((runtime['model'],runtime['effort'],runtime['used_tokens'],runtime['context_window'],runtime['context_state'],runtime['source']),
                             ('claude-opus-5-5','high',534721,1000000,'available','last_request'),card)  # 12-14: the window comes from claude_context
        # a Claude from before 10-26 still names the context on its Usage button, and that is read first
        runtime=self._reading(['Model: Opus 5.5 High','Usage: Context 610k / 1M (61%), Weekly: 14%'],['53% used','526k / 1M'],line)['runtime']
        self.assertEqual((runtime['used_tokens'],runtime['percent'],runtime['effort']),(610000,61,'high'))
    def test_exact_session_url_even_with_same_title(self):
        doc=SimpleNamespace(Exists=lambda *a:True,GetLegacyIAccessiblePattern=lambda:SimpleNamespace(Value='https://claude.ai/epitaxy/wrong'))
        desk=Desktop();desk._claude_root=lambda:(1,SimpleNamespace(DocumentControl=lambda **kw:doc));desk._value=lambda _:''
        with self.assertRaises(chats.ChatError):Controller(desk)._document({'id':'wanted','title':'same'})
    def test_menu_choice_and_duplicate_request(self):
        ctrl=Control();c=Controller(Desktop());c._dismiss_popup=lambda *a:None;c._confirm_model_switch=lambda *a:False;item={'id':'s','title':'test'};s={'model':'a','effort':'low','mode':'plan','recorded_at':100}
        option={'name':'Model B','type':'MenuItemControl','selected':False};c._menu=lambda *a:[(ctrl,option)];c._read=lambda _: {'settings':{'model':'b'}}
        revision=signature([{k:v for k,v in s.items() if k!='recorded_at'},['Model B']]);token=c._ticket('s','model',option,revision)
        with patch('claude_control.chats.find',return_value=item),patch('claude_control.settings',return_value=s):
            self.assertTrue(c.choose('s',token)['ok']);self.assertEqual(ctrl.calls,1)
            with self.assertRaises(chats.ChatError):c.choose('s',token)
            token=c._ticket('s','model',option,'stale')
            with self.assertRaises(chats.ChatError):c.choose('s',token)
            self.assertEqual(ctrl.calls,1)
    def test_mode_list_kept_and_pick_applied_by_name(self):
        # 10-11: the phone lists the modes at once from the last desktop read and sends only the name it picked
        import tempfile
        ask,plan=Control(),Control();c=Controller(Desktop());c._dismiss_popup=lambda *a:None
        item={'id':'s','title':'test'};s={'model':'a','effort':'low','mode':'auto','recorded_at':100}
        options=[(ask,{'name':'Ask permissions','type':'MenuItemControl','selected':False}),(plan,{'name':'Plan mode','type':'MenuItemControl','selected':False})]
        labels=['Auto','Plan']  # the mode button by the message box: still Auto right after the click, then Plan
        c._menu=lambda *a:options;c._read=lambda _:{'settings':s,'mode_label':labels.pop(0) if len(labels)>1 else labels[0]}
        with tempfile.TemporaryDirectory() as tmp,patch('claude_control.chats.find',return_value=item),patch('claude_control.settings',return_value=s):
            c.modes_path=Path(tmp)/'claude-modes.json';c.modes=[]
            result=c.select_setting('s','mode','Plan mode')
            self.assertEqual((plan.calls,ask.calls),(1,0))
            self.assertEqual(result['state']['mode_label'],'Plan')
            self.assertEqual([m['name'] for m in load_modes(c.modes_path)],['Ask permissions','Plan mode'])
            with self.assertRaises(chats.ChatError):c.select_setting('s','mode','Manual')  # no longer offered: nothing clicked
            self.assertEqual((plan.calls,ask.calls),(1,0))
            labels[:]=['Auto']  # the desktop never follows: say so instead of claiming the switch
            with self.assertRaises(chats.ChatError):c.select_setting('s','mode','Ask permissions')
    def test_auto_can_be_picked_but_never_a_blanket_bypass(self):
        # 10-12: the user's sessions run in Auto, and a pick of Plan on the phone could not be undone there
        for name in ('Auto Runs without asking.','Manual Always ask before making changes','Plan Create a plan before making changes','Ask permissions','Plan mode'):
            self.assertTrue(MODE_CHOICES.match(name),name)
        for name in ('Skip all approvals Claude never pauses, even for unsafe actions.','Bypass permissions Accepts all permissions',
                     'Accept edits Automatically accept all file edits','Automatically approve Claude handles permission decisions'):
            self.assertFalse(MODE_CHOICES.match(name),name)
    def test_auto_is_found_by_its_first_word(self):
        # 10-12 on the PC: Auto read 'Auto Claude handles permission decisions' while on, 'Auto Recommended Claude handles…'
        # once Plan was; picked by its whole name as last read, it was not found and Plan could not be left
        import tempfile
        auto,plan=Control(),Control();c=Controller(Desktop());c._dismiss_popup=lambda *a:None
        item={'id':'s','title':'test'};s={'model':'a','effort':'low','mode':'plan','recorded_at':100}
        options=[(auto,{'name':'Auto Recommended Claude handles permission decisions','type':'RadioButtonControl','selected':False}),
                 (plan,{'name':'Plan Create a plan before making changes','type':'RadioButtonControl','selected':True})]
        labels=['Plan','Auto']  # the mode button by the message box: still Plan right after the click, then Auto
        c._menu=lambda *a:options;c._read=lambda _:{'settings':s,'mode_label':labels.pop(0) if len(labels)>1 else labels[0]}
        with tempfile.TemporaryDirectory() as tmp,patch('claude_control.chats.find',return_value=item),patch('claude_control.settings',return_value=s):
            c.modes_path=Path(tmp)/'claude-modes.json';c.modes=[]
            result=c.select_setting('s','mode','Auto Claude handles permission decisions')
        self.assertEqual((auto.calls,plan.calls),(1,0));self.assertEqual(result['state']['mode_label'],'Auto')
    def test_a_mode_list_kept_before_auto_was_allowed_is_read_again(self):
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            path=Path(tmp)/'claude-modes.json'
            path.write_text(json.dumps([{'name':'Manual Always ask before making changes'},{'name':'Plan Create a plan before making changes'}]),encoding='utf-8')
            self.assertEqual(load_modes(path),[])  # kept without Auto: the phone reads the desktop menu once more
            path.write_text(json.dumps({'version':2,'modes':[{'name':'Auto Runs without asking.'}]}),encoding='utf-8')
            self.assertEqual(load_modes(path),[{'name':'Auto Runs without asking.'}])
            self.assertEqual(load_modes(Path(tmp)/'missing.json'),[])
    def test_stale_plan_and_old_stop_rejected(self):
        c=Controller(Desktop());c._read=lambda _:{'action_revision':'new','running':True,'stop_revision':'new-turn'}
        c._action_state=lambda _:('new',None)  # 10-11: actions check the dock alone, without a full _read
        with patch('claude_control.chats.find',return_value={'id':'s'}):
            for kind,revision in [('action','old'),('stop','old-turn')]:
                token=c._ticket('s',kind,{'name':'Execute'},revision)
                with self.assertRaises(chats.ChatError):c.choose('s',token)
    def card_choice(self,target,option):
        """A Controller whose desktop shows a question card holding target; returns it and a press via choose."""
        card=SimpleNamespace(ClassName='epitaxy-approval-card relative isolate flex flex-col',Name='Q')
        c=Controller(Desktop());asked=[];logged=[]
        c.desktop._claude_ask=lambda root,doc=None:asked.append((root,doc)) or card
        c.desktop._claude_show=lambda hwnd:None;c.desktop.log=logged.append
        c.desktop.auto=SimpleNamespace(WalkControl=lambda node,maxDepth=30:iter([(target,2)]))
        c._document=lambda item:(1,'root','doc');c._dock_read=lambda box:([option],None);c._read=lambda item:{}
        def press():
            with patch('claude_control.chats.find',return_value={'id':'s','title':'t'}),patch('claude_control.chats.conv_path',return_value=None),patch('claude_control.time.sleep'):
                revision,box=c._action_state({'id':'s'})
                self.assertIs(box,card)
                return c.choose('s',c._ticket('s','action',option,revision))
        return c,card,asked,logged,press
    def test_a_card_button_is_pressed_even_out_of_view(self):
        # 10-26: Claude's new window asks in a card among the messages, which the PC may show scrolled away
        option={'type':'ButtonControl','name':'Next'}
        target=SimpleNamespace(ControlTypeName='ButtonControl',Name='Next',IsOffscreen=True,ClassName='cds-reset group/btn')
        c,card,asked,logged,press=self.card_choice(target,option);pressed=[];c._invoke=pressed.append
        press()
        self.assertEqual(pressed,[target]);self.assertEqual(asked,[('root','doc')]*2)
    def test_an_answer_option_is_picked_with_a_click_and_logged(self):
        # 10-27 08:19: UI Automation's press only moved the focus to an option, so Next sent Claude's first option
        option={'type':'ButtonControl','name':'选项乙 随便选'}
        target=SimpleNamespace(ControlTypeName='ButtonControl',Name='选项乙 随便选',IsOffscreen=False,ClassName='epitaxy-answer-option flex w-full')
        c,card,asked,logged,press=self.card_choice(target,option)
        c._invoke=lambda ctrl:self.fail('an answer option is never pressed through UI Automation');picked=[]
        c._pick=lambda item,box,ctrl:picked.append((box,ctrl)) or 'Next'
        self.assertEqual(press()['text'],'已在电脑上选好，并点了「下一题」')
        self.assertEqual(picked,[(card,target)]);self.assertIn('手机上选了「选项乙 随便选」，并点了「下一题」',logged[-1])
        def refuse(item,box,ctrl):raise chats.ChatError('电脑上没有选上这一项，没有往下走；请在电脑上选')
        c._pick=refuse
        with self.assertRaises(chats.ChatError):press()
        self.assertIn('没选上',logged[-1])
    def test_one_choice_goes_on_by_itself_and_several_do_not(self):
        class Option:
            ClassName='epitaxy-answer-option flex';Name='选项乙 随便选'
            def __init__(self,states):self.states=list(states)
            def GetTogglePattern(self):return SimpleNamespace(ToggleState=self.states.pop(0) if len(self.states)>1 else self.states[0])
        nxt=SimpleNamespace(ControlTypeName='ButtonControl',Name='Next',IsEnabled=True)
        card=SimpleNamespace(ClassName='epitaxy-approval-card relative',Name='选哪个？')
        def run(multi,states):
            c=Controller(Desktop());clicked=[];pressed=[];given=[]
            c._document=lambda item:(7,'root','doc')
            c.desktop._keyboard_owner=lambda:'notepad';c.desktop._give_back_keyboard=given.append
            c.desktop._click_control=lambda hwnd,ctrl:clicked.append((hwnd,ctrl))
            c.desktop.auto=SimpleNamespace(WalkControl=lambda node,maxDepth=30:iter([(nxt,2)]))
            def invoke(ctrl):pressed.append(ctrl);card.Name='下一题的问题'
            c._invoke=invoke;card.Name='选哪个？';option=Option(states[:1])  # the one found before the click keeps its state
            current=Option(states[1:] or states)  # 10-27 09:39: the pick showed when the option was read anew
            c.desktop._find=lambda scope,kind,name=None:[current] if scope is card else []
            questions=[{'question':'选哪个？','multiSelect':multi,'options':[]}]
            with patch('claude_control.pending_questions',return_value=questions),patch('claude_control.chats.conv_path',return_value=None),\
                 patch('claude_control.time.sleep'),patch('claude_control.time.monotonic',side_effect=iter(range(0,1000,1)).__next__):
                try:went=c._pick({'id':'s'},card,option)
                except chats.ChatError:went='refused'
            self.assertEqual((clicked,given),([(7,option)],['notepad']))  # the keyboard goes back however it ends
            return went,pressed
        self.assertEqual(run(False,[0,0,1]),('Next',[nxt]))  # one choice: picked, then Next
        self.assertEqual(run(True,[0,1]),('',[]))           # several: each tap picks one more, Submit stays the phone's
        self.assertEqual(run(False,[0]),('refused',[]))     # never shown as picked: nothing goes on
    def test_the_open_question_comes_from_the_record(self):
        import tempfile
        from claude_control import pending_questions
        ask={'type':'assistant','message':{'content':[{'type':'tool_use','id':'t1','name':'AskUserQuestion','input':{'questions':[
            {'question':'选哪个？','multiSelect':False},{'question':'还要哪些？','multiSelect':True}]}}]}}
        done={'type':'user','message':{'content':[{'type':'tool_result','tool_use_id':'t1','content':'answered'}]}}
        with tempfile.TemporaryDirectory() as folder:
            path=Path(folder)/'r.jsonl';path.write_text(json.dumps(ask,ensure_ascii=False)+'\nnot json\n',encoding='utf-8')
            self.assertEqual([q['multiSelect'] for q in pending_questions(path)],[False,True])
            with path.open('a',encoding='utf-8') as f:f.write(json.dumps(done)+'\n')
            self.assertIsNone(pending_questions(path))
        self.assertIsNone(pending_questions(None))
    def test_the_actions_list_is_left_out_while_a_question_shows(self):
        # 10-26 23:09: the phone apps drew the actions as a second card of raw button names under the question
        options=[{'type':'ButtonControl','name':'选项甲 随便选'},{'type':'ButtonControl','name':'Next'}]
        prompt={'title':'Q','progress':None,'choices':[{'name':'选项甲 随便选','label':'选项甲','description':'','pressed':True}],
                'nav':[{'name':'Next','label':'下一题'}],'other':None}
        c=Controller(Desktop())
        model=SimpleNamespace(Name='Model: Opus 5.5 High',IsOffscreen=False,IsEnabled=True)
        c.desktop._find=lambda scope,kind,name=None:[model] if kind=='ButtonControl' else [];c.desktop._claude_unminimize=lambda:None
        c.desktop._claude_ask=lambda root,doc=None:'card';c.desktop._claude_dock=lambda root:None
        c._document=lambda item:(1,'root','doc');c._dock_read=lambda box:(options,json.loads(json.dumps(prompt)))
        with patch('claude_control.settings',return_value={}),patch('claude_control.chats.conv_path',return_value=None),\
             patch('claude_control.chats.summary',return_value={'status':'idle'}):
            state=c._read_once({'id':'s','title':'t'})
        self.assertEqual(state['actions'],[])
        tokens=[part['token'] for part in state['prompt']['choices']+state['prompt']['nav']]
        self.assertTrue(all(t in c.choices for t in tokens))  # the question's own parts carry the tokens

if __name__=='__main__':unittest.main()
