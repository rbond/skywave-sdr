"""Build a public-safety candidate index from the FCC's original ULS archive.

Only licensee names, callsigns and fixed transmitter/frequency details are retained.
Source: https://data.fcc.gov/download/pub/uls/complete/l_LMpriv.zip
The archive is streamed; its multi-GB DAT members are not extracted to disk.
"""
import argparse, collections, datetime, io, json, sqlite3, zipfile
from pathlib import Path

SERVICES={'PW','GE','GF','GP','SG','SL','SY','YE','YF','YP','YW','QM','SP'}
TRUNKED={'SY','YE','YF','YP','YW'}
def fields(archive,name):
    with archive.open(name) as member:
        for line in io.TextIOWrapper(member,encoding='latin1'):
            yield line.rstrip('\r\n').split('|')
def coordinate(d,m,s,direction):
    value=float(d)+float(m)/60+float(s)/3600
    return -value if direction in {'S','W'} else value

def build(source,destination,asof):
    z=zipfile.ZipFile(source)
    licenses={}
    for a in fields(z,'HD.dat'):
        if len(a)<44 or a[5]!='A' or a[6] not in SERVICES: continue
        try:
            expiry=datetime.datetime.strptime(a[8],'%m/%d/%Y').date()
            if expiry<asof:continue
        except ValueError:continue
        licenses[a[1]]={'call':a[4],'service':a[6],'expiry':a[8],'action':a[43],'name':''}
    print('Active public-safety licenses:',len(licenses),flush=True)
    for a in fields(z,'EN.dat'):
        if len(a)>7 and a[1] in licenses and a[5]=='L':licenses[a[1]]['name']=a[7].strip()
    sites={}
    for a in fields(z,'LO.dat'):
        if len(a)<27 or a[1] not in licenses or a[6]!='F':continue
        try:
            lat=coordinate(a[19],a[20],a[21],a[22]);lon=coordinate(a[23],a[24],a[25],a[26])
            if not(-90<=lat<=90 and -180<=lon<=180) or (lat==0 and lon==0):continue
        except ValueError:continue
        sites[(a[1],a[8])]=(lat,lon,a[12],a[13],a[14])
    print('Fixed geolocated sites:',len(sites),flush=True)
    frequencies={}
    for a in fields(z,'FR.dat'):
        if len(a)<11 or (a[1],a[6]) not in sites or not a[8].startswith(('FB','FX')):continue
        try:hz=round(float(a[10])*1e6)
        except ValueError:continue
        if not 25_000_000<=hz<=1_766_000_000:continue
        key=(a[1],a[6],hz)
        if key not in frequencies:frequencies[key]=[set(),set()]
        frequencies[key][0].add(a[8])
    for a in fields(z,'EM.dat'):
        if len(a)<10 or a[1] not in licenses:continue
        try:key=(a[1],a[5],round(float(a[7])*1e6))
        except ValueError:continue
        if key in frequencies:frequencies[key][1].add(a[9])
    destination=Path(destination);destination.parent.mkdir(parents=True,exist_ok=True)
    connection=sqlite3.connect(str(destination)+'.new')
    connection.executescript('''CREATE TABLE candidates (id INTEGER PRIMARY KEY, callsign TEXT, licensee TEXT, service TEXT, city TEXT, county TEXT, state TEXT, latitude REAL, longitude REAL, frequency INTEGER, emissions TEXT, station_class TEXT, support TEXT, expires TEXT, updated TEXT, license_id TEXT);
    CREATE TABLE metadata (key TEXT PRIMARY KEY,value TEXT);''')
    rows=[]
    for (uid,loc,hz),(classes,emissions) in frequencies.items():
        lic=licenses[uid];lat,lon,city,county,state=sites[(uid,loc)]
        has_analog=any(e.endswith(('F3E','G3E')) for e in emissions)
        # Mixed voice authorizations are not proof that the live traffic is analog.
        has_digital=any(e.endswith(('F1E','F7E','F1W','F7W','G1E','D1E','F2D','F1D','FXE','FXD')) for e in emissions)
        if lic['service'] in TRUNKED:support='Trunked — decoder needed'
        elif has_digital:support='Digital/mixed — decoder needed'
        elif has_analog:support='Analog FM licensed — unverified'
        else:support='Mode unknown — verify license'
        rows.append((lic['call'],lic['name'] or lic['call'],lic['service'],city,county,state,lat,lon,hz,','.join(sorted(emissions)),','.join(sorted(classes)),support,lic['expiry'],lic['action'],uid))
    connection.executemany('INSERT INTO candidates VALUES (NULL,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)',rows)
    stamp=z.read('counts').decode('latin1').splitlines()[0]
    connection.executemany('INSERT INTO metadata VALUES (?,?)',[('source','FCC ULS l_LMpriv.zip'),('published',stamp),('asof',str(asof)),('count',str(len(rows))),('schema','1')])
    connection.executescript('CREATE INDEX locations ON candidates(latitude,longitude); CREATE INDEX callsigns ON candidates(callsign);')
    connection.commit();connection.close()
    Path(str(destination)+'.new').replace(destination)
    print('Indexed frequencies:',len(rows),'bytes:',destination.stat().st_size,flush=True)

if __name__=='__main__':
    p=argparse.ArgumentParser();p.add_argument('archive');p.add_argument('output');p.add_argument('--asof',required=True)
    a=p.parse_args();build(a.archive,a.output,datetime.date.fromisoformat(a.asof))
