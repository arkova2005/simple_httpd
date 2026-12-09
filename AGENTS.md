# AGENTS.md

## Окружение
- Хост-система: Windows.
- Среда сборки и запуска: **WSL (Ubuntu / Linux)**. 
- ВАЖНО: Проект использует Linux-специфичные системные вызовы (epoll, TCP_CORK). 
- **НИКОГДА** не пытайся собирать проект или запускать тесты через Windows PowerShell или CMD. Все команды (`dune build`, `dune runtest`) должны выполняться строго в терминале WSL (Linux).
- Язык: OCaml 5.3+
- Система сборки: Dune

## Сборка и тесты
- Сборка: `dune build`
- Тесты: `dune runtest`
- ПРАВИЛО: Перед любыми изменениями убедись, что исходные тесты проходят. После твоих изменений они не должны ломаться.

## Задача (Лабораторная)
Реализовать систему HTTP-кэширования.
Нужно создать модули:
1. CacheControl (парсинг и генерация заголовков Cache-Control и Expires)
2. ETag (генерация/валидация, strong/weak, If-None-Match)
3. ResponseCache (хранение в памяти, лимит размера, TTL, инвалидация)
4. CacheFilter (фильтр для интеграции с Simple_httpd.Route.Filter.t)

Требования: 
- Использовать Simple_httpd.Headers и Simple_httpd.Response.
- Потокобезопасность (OCaml 5 domains или Async.Mutex).
- Написать тесты в tests/cache_tests.ml.
- Сделать пример в examples/caching.ml.