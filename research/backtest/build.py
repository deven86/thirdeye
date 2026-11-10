import time, bt
t=time.time()
stocks, idx = bt.build(force=True)
print(len(stocks), 'stocks', {k: len(v) for k,v in idx.items()}, round(time.time()-t,1), 's')
F=stocks['RELIANCE']
import numpy as np
i=F['n']-1
print('RELIANCE last', F['dates'][i], 'close', F['c'][i], 'rsi', round(F['rsi'][i],1), 'adx', round(F['adx'][i],1), 'atr', round(F['atr'][i],2),
      'lean', F['lean'][i], 'score_raw', round(F['score_raw'][i],1), 'sma200', round(F['sma200'][i],1))
