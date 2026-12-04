/* Shared rule: authoritative Italian option label, not price or translated text. */
(()=>{"use strict";const isPlus=o=>/^[\t\n\v\f\r ]*\+/.test(String(o?.label??""));const count=items=>items.filter(isPlus).length;window.hwPlusLimit=Object.freeze({max:3,isPlus,count,canAdd:(items,o)=>!isPlus(o)||count(items)<3,valid:items=>count(items)<=3});})();
