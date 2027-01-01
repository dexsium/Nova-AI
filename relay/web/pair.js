"use strict";
const data=location.hash.slice(1);
const button=document.getElementById("open");
if (/^[A-Za-z0-9_-]{80,4096}$/.test(data)) {
  button.href="novaai://pair?data="+data;
  button.hidden=false;
} else {
  document.getElementById("status").textContent="Ссылка сопряжения отсутствует или повреждена. Создайте новое приглашение в Nova AI Host.";
}
