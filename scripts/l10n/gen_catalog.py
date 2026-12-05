"""根据编译器导出的字符串 + 代码里的 L("…") 生成 HuiLedger/Localizable.xcstrings。
用法：先用 Debug 编译一次 Mac 版（derivedDataPath /tmp/hui_mac_dbg），再运行 python3 scripts/l10n/gen_catalog.py；
输出里 missing 的就是还没翻译的文字，补进 translations.py 后重跑。"""
import json,glob,re,sqlite3,os,sys
sys.path.insert(0,os.path.dirname(os.path.abspath(__file__))); from translations import T, PLURAL_EN
ROOT=os.path.abspath(os.path.join(os.path.dirname(os.path.abspath(__file__)),'..','..'))
D='/tmp/hui_mac_dbg/Build/Intermediates.noindex/HuiLedger.build/Debug/HuiLedger.build/Objects-normal/arm64/'
keys=set()
for f in glob.glob(D+'*.stringsdata'):
    d=json.load(open(f))
    if 'RevolutParser' in d['source'] or 'DebugSeed' in d['source']: continue
    for t,arr in d.get('tables',{}).items():
        for e in arr: keys.add(e['key'])
for f in glob.glob(ROOT+'/HuiLedger/*/*.swift'):
    for m in re.finditer(r'\bL\("((?:[^"\\]|\\.)*)"', open(f).read()):
        keys.add(m.group(1).replace('\\n','\n').replace('\\"','"'))
src=open(ROOT+'/HuiLedger/Views/LedgerViews.swift').read()
for g in ('expenseCategories','incomeCategories'):
    keys|=set(re.findall(r'"([^"]+)"', re.search(g+r' = \[(.*?)\]',src).group(1)))
keys|={"现金","银行手续","烂账损失","其余","详情页","列表"}
keys={k for k in keys if re.search(r'[\u4e00-\u9fa5円、]',k) or '–' in k or '·' in k}
missing=sorted(k for k in keys if k not in T)
def unit(v): return {"stringUnit":{"state":"translated","value":v}}
strings={}
for k in sorted(keys):
    loc={"zh-Hans":unit(k)}
    if k in T: loc["ja"]=unit(T[k][0]); loc["en"]=unit(T[k][1])
    if k in PLURAL_EN:
        one,other=PLURAL_EN[k]
        loc["en"]={"variations":{"plural":{"one":unit(one),"other":unit(other)}}}
    strings[k]={"localizations":loc}
json.dump({"sourceLanguage":"zh-Hans","strings":strings,"version":"1.0"},
          open(ROOT+'/HuiLedger/Localizable.xcstrings','w'),ensure_ascii=False,indent=2)
print('keys',len(keys),'missing',len(missing)); print('\n'.join(missing))
