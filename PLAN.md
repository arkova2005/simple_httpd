# План: система HTTP-кэширования для simple_httpd

Я ничего не менял, только читал код. Сборку и тесты в WSL тоже не запускал.

## 0. Что показал анализ кода

Эти факты определяют архитектуру.

1. **Фильтр не может сам вернуть ответ.**
   - `Filter.t = 'a Request.t -> 'a Request.t * (Response.t -> Response.t)`.
   - Фильтр может изменить запрос и ответ, но не может пропустить хендлер.
   - Хендлер всегда вызывается, а `filter r` применяется к ответу внутри `resp` (`Server.ml:294`).
   - Для настоящего cache-hit нужен механизм раннего ответа. Он описан в разделе 2.5.
2. **Составные фильтры.**
   - `compose_cross f1 f2` работает как луковица: запрос идёт в `f2`, потом в `f1`, ответ идёт в `f1`, потом в `f2`.
   - Значит, `f2` является самым внешним.
   - `compose_embrace` так не работает, потому что ответ идёт в `f2`, потом в `f1`. CacheFilter нужно комбинировать только через `compose_cross`.
3. **Заголовки.**
   - `Headers.header` это закрытый enum, собранный из IANA CSV плюс список `extra` в `src/gen/compile_headers_common.ml`.
   - Неизвестные заголовки при разборе молча отбрасываются (`Invalid_header`).
   - Есть `Cache_Control`, `Cache_Status`, `Age`, `ETag`, `Expires`, `Vary`, `Last_Modified`, `If_*`. Заголовка `X-Cache` нет.
   - `Headers.get` возвращает только первое вхождение.
   - `Cookie` выносится из `req.headers` в `req.cookies`. Заголовок `Vary: Cookie` поэтому нельзя прочитать через `Request.get_header`.
4. **Dir уже частично кэширует, и с багами** (`Dir.ml:352-378`).
   - Отправляет `ETag = "%.4f"` от mtime и `Cache-Control: public,no-cache`.
   - Сравнение `If-None-Match` только по равенству строк: нет `W/`, списков и `*`.
   - В `If-Modified-Since` условие инвертировано: `date_to_epoch str <= t`. Должно быть `mtime <= date`, с округлением секунд. Сейчас это не проявляется, потому что `Last-Modified` нигде не отправляется (в `src/` нет ни одного `Last_Modified`).
   - Ответ 304 идёт без `ETag` и `Cache-Control`, что нарушает RFC 9110 §15.4.5.
   - `Age = start_time - mtime` не соответствует семантике `Age`.
   - Один и тот же `~filter` навешивается на GET, PUT и DELETE.
   - Dir отдаёт `Content-Encoding: deflate` из предсжатых `Embedded_fs`, но без `Vary: Accept-Encoding`.
   - Тела у Dir бывают `File` (fd для sendfile), `Stream` (chaml-страницы, чанками) и `String`.
5. **Camlzip.**
   - Фильтр сжимает только `String` больше 16 КБ и `Stream`, превращая их в `Stream` без размера.
   - Он не добавляет `Vary`.
   - Тело `File` он не трогает.
6. **Сессии.**
   - `Session.filter` по умолчанию вешает `Set-Cookie` на каждый ответ.
   - Такой ответ нельзя класть в общий кэш.
7. **Ошибки хендлеров.**
   - `Response.fail_raise` бросает `Headers.Bad_req`, и этот путь обходит response-часть фильтра.
   - Поэтому кэширование 404 из хендлеров, бросающих исключение, невозможно.
8. **`Async.Mutex` непригоден для кэша.**
   - Он построен на eventfd.
   - При конкуренции делает `perform (Lock …)`, то есть требует обработчик эффектов планировщика.
   - В обычном `Domain.spawn` в тесте это даст `Effect.Unhandled`.
   - Блокировка привязана к «текущему клиенту» и держится через `yield`.
   - Это подтверждает выбор в пользу `Atomic`, разрешённый ТЗ.
9. **Инфраструктура.**
   - В `Util.mli` уже есть `update_atomic` и `get_update_atomic` (CAS-цикл).
   - В `Util` есть `date_of_epoch` и `date_to_epoch`.
   - `digestif` уже в зависимостях (используется SHA1 в WebSocket).
   - Тесты в `tests/dune` работают через shell-скрипты, `diff` с `.expect` и `(locks /port)`.
   - Новые модули нужно добавить в `Simple_httpd.ml` и `Simple_httpd.mli`, иначе наружу они не попадут.
10. **Прочее.**
    - HEAD маршрутизируется как GET (`Route.insert`), а `Response.output_` отбрасывает тело для HEAD.
    - `make_raw ""` превращается в `Void` без `Content-Length`.
    - Существующие `.expect` не содержат заголовков кэширования, так что правки Dir их не сломают.

## 1. Архитектура модулей

Файлы: `src/CacheControl.ml(i)`, `ETag.ml(i)`, `ResponseCache.ml(i)`, `CacheFilter.ml(i)`. Все они пишутся как чистые модули без глобального состояния.

### 1.1 CacheControl (чистый, без побочных эффектов)

```ocaml
type t = {
  max_age : int option; s_maxage : int option;
  no_cache : bool; no_store : bool;
  private_ : bool; public : bool;
  must_revalidate : bool; proxy_revalidate : bool;
  no_transform : bool;
  extensions : (string * string option) list;   (* неизвестные директивы сохраняются *)
}
val empty : t
val parse : string -> t
val to_string : t -> string                     (* стабильный порядок директив *)
val of_headers : Headers.t -> t                 (* сливает ВСЕ строки Cache-Control и Pragma: no-cache *)
val set_in : t -> Headers.t -> Headers.t        (* ставит Cache-Control *)

module Expires : sig
  val parse : string -> float option            (* неверная дата означает «уже истёк» *)
  val to_string : float -> string
  val set_in : float -> Headers.t -> Headers.t
end

val freshness_lifetime : shared:bool -> t -> headers:Headers.t -> float option
(* s-maxage (shared) > max-age > Expires − Date > эвристика 10% от (Date − Last-Modified) *)
val is_storable : shared:bool -> t -> bool
```

- `Request.t` в API CacheControl не попадает, он зависит только от `Headers`.
- Парсер учитывает:
  - регистр имён;
  - `max-age="60"` в кавычках;
  - дубликаты директив;
  - мусорные и переполняющиеся числа (RFC 9111 §4.2.1: считать устаревшим);
  - `no-cache="Set-Cookie"` и `private="..."` со списками полей.
- Для расширения предусмотрены `stale-while-revalidate` и `immutable`, но они не обязательны.

### 1.2 ETag

```ocaml
type t = { weak : bool; value : string }
val strong : string -> t   val weak : string -> t
val parse : string -> t option           (* "x" | W/"x" *)
val parse_list : string -> [`Any | `Tags of t list]   (* If-None-Match: *, "a", W/"b" *)
val to_string : t -> string
val strong_equal : t -> t -> bool
val weak_equal   : t -> t -> bool

type algo = MD5 | SHA1 | SHA256
val of_string : ?algo:algo -> ?weak:bool -> string -> t
(* тот же хеш в потоковом варианте нужен тапу из 1.4: *)
val hasher : ?algo:algo -> unit -> (string -> unit) * (unit -> t)

type verdict = Proceed | Not_modified | Precondition_failed
val evaluate :
  meth:Method.t -> req_headers:Headers.t ->
  etag:t option -> last_modified:float option -> exists:bool -> verdict
```

Порядок проверки условий по RFC 9110 §13.2.2:
1. `If-Match`: сравнение strong. Несовпадение даёт 412.
2. `If-Unmodified-Since`.
3. `If-None-Match`: сравнение weak. Для GET/HEAD совпадение даёт 304, для остальных методов 412. `*` совпадает, если ресурс существует.
4. `If-Modified-Since`: проверяется только при отсутствии `If-None-Match`, и только для GET/HEAD.

Для `If-Modified-Since` нужно сравнение `floor(mtime) <= date`. Поддержку форматов дат старше IMF-fixdate можно включить опционально.

### 1.3 ResponseCache

Хранилище строится на `Atomic` и неизменяемых структурах.

```ocaml
type t
type key = { host : string; path : string (* с отсортированным query *); }
type entry = {
  code; headers : Headers.t (* без hop-by-hop, Set-Cookie, Age, Content-Length *);
  body : string;                     (* только String: неизменяемо и безопасно делить между доменами *)
  stored_at : float; initial_age : float;
  etag : ETag.t option; last_modified : float option;
  cc : CacheControl.t;
  vary : (Headers.header * string) list;      (* снимок значений запроса *)
  tags : string list; size : int;
  last_access : float Atomic.t;
}
type config = { max_bytes; max_entries; max_entry_bytes; shards : int; now : unit -> float; shared : bool }

val create : ?config:config -> unit -> t
val find : t -> key -> req_headers:Headers.t -> [`Fresh of entry | `Stale of entry | `Miss]
val add : t -> key -> ?tags:string list -> entry -> unit    (* может вытеснить другие записи *)
val invalidate_url : t -> key -> unit                       (* все Vary-варианты *)
val invalidate_pattern : t -> string -> int                 (* glob со * и ?, без новых зависимостей *)
val invalidate_tag : t -> string -> int
val clear : t -> unit
val purge_expired : t -> int
val stats : t -> { hits; misses; stores; evictions; invalidations; entries; bytes; hit_rate }
```

- **Ключ.** Первичный ключ это `(host, path+query)`. Внутри него хранится список вариантов по `Vary`.
  - Значения `Accept-Encoding` нормализуются: набор токенов без `q`.
  - `Vary: *`, `Vary: Cookie` и неизвестные имена заголовков означают «не кэшировать».
  - Число вариантов на ключ ограничено, например 8.
- **Метод.** В ключе метод не нужен: хранятся только ответы на GET, а HEAD обслуживается из них.
- **Состояние.** Массив из `shards` значений `Atomic.t`, каждое с иммутабельным состоянием:
  - `Map: key → variants`;
  - индекс `tag → keys`;
  - `bytes`.
- **Вытеснение и TTL.**
  - Вытеснение выполняется при `add` (подробности в разделе 3).
  - TTL проверяется лениво при `find`, плюс `purge_expired` при вставке.
  - Опционально есть `ResponseCache.janitor` для периодической чистки через `Async.spawn ~detached ~sleep`. Нужно проверить семантику `Server.run ?start_functions` (по доменам ли они запускаются).
- **Часы.** Параметр `now` позволяет тестировать TTL без `sleep`.

### 1.4 CacheFilter

```ocaml
type policy =
  | Auto                                    (* уважать заголовки хендлера *)
  | Bypass                                  (* исключить маршрут *)
  | Override of { ttl : float; public : bool; tags : string list; ... }

val filter :
  ?cache:ResponseCache.t -> ?policy:(Input.t Request.t -> policy) ->
  ?rules:(string * policy) list ->          (* glob по пути, первое совпадение *)
  ?ignore_cookies:bool -> ?honor_request_cc:bool ->
  ?cache_streams_up_to:int ->
  unit -> Input.t Route.Filter.t

val invalidating : ?cache:ResponseCache.t -> ?tags:string list -> unit -> Input.t Route.Filter.t
(* для маршрутов записи: после 2xx/3xx сбрасывает тот же URL (RFC 9111 §4.4) и теги *)
```

**Запросный этап:**
1. Методы кроме GET/HEAD пропускаются без кэширования.
2. Обход кэша происходит, если:
   - политика `Bypass`;
   - в запросе есть `Authorization`;
   - в запросе есть `Cookie` (если не `ignore_cookies`);
   - в запросе есть `Range`;
   - в запросе `Cache-Control: no-cache` или `no-store` (если включён `honor_request_cc`).
3. Поиск записи по ключу и `Vary`.
4. При свежей записи (HIT) вызывается `ETag.evaluate`. Результат: 304, 412 или 200 из кэша. Ответ получает:
   - `Age`;
   - `X-Cache: HIT`;
   - `Cache-Status`;
   - `Content-Length: 0` для пустого тела.
5. При HIT в обход хендлера ответ отправляется через механизм раннего ответа (раздел 2.5).
6. Иначе возвращается `(req, response_transform)` с замыканием, которое помнит ключ, значения `Vary` и время старта.

**Ответный этап (MISS):**
- Решение о хранении:
  - код из набора `{200, 203, 301, 308, 404*, 410}` (* только для ответов, вернувшихся значением, а не исключением);
  - нет `Set-Cookie`;
  - нет `no-store` и `private`;
  - нет `Vary: *`;
  - при `no-cache` запись нужна только для ревалидации.
- Если `Content-Encoding` есть, а `Vary` нет, добавляется `Vary: Accept-Encoding`.
- Если `ETag` отсутствует, он генерируется из тела.
- Если `Cache-Control` отсутствует, ставится политика по умолчанию. Также добавляется `Date`.
- Если клиентское условие совпадает с только что построенным `ETag`, ответ заменяется на 304 (тело закрывается, `post` сохраняется).
- Всегда добавляется `X-Cache: MISS`.

**Какие тела можно хранить:**
- `String` сохраняется напрямую.
- `Stream` оборачивается в тап (`Input.make`), который копирует байты в `Buffer`. Одновременно в него подаётся `hasher` из 1.2.
  - Размер ограничен `cache_streams_up_to`, при превышении запись отменяется.
  - При EOF строится неизменяемая строка, и вызывается `ResponseCache.add`. Клиент при этом не ждёт.
  - Это нужно для динамических страниц chaml, которые отдаются чанками.
  - Тап должен сохранить `post` и `close` исходного ответа.
- `File` и `Void` не хранятся (страничный кэш ОС и так работает). Для `File` применяется только валидация и заголовки.

**Ревалидация устаревших записей (RFC-совместимая):**
- Запрос расширяется `If-None-Match` или `If-Modified-Since` из сохранённой записи.
- Если хендлер вернул 304 (Dir это умеет), в ответе отдаётся сохранённое тело и обновляется `stored_at`.
- Это второй этап работ, не блокирующий минимальный результат.

### 1.5 Новый заголовок X-Cache

Добавляем `["X-Cache"; "nonstandard"; ""; "..."]` в `extra` файла `src/gen/compile_headers_common.ml`, по аналогии с `X-CSRF-Token`. Тогда появится `Headers.X_Cache`. Одновременно отправляем стандартный `Cache-Status` (RFC 9211). Редактировать сам IANA-CSV нельзя: `Makefile` перекачивает его при отсутствии.

## 2. Интеграция

### 2.1 Dir

- Подключение через существующий параметр: `Dir.add_dir_path ~filter:(CacheFilter.filter cache ~policy:…) …`. Один и тот же фильтр попадает на GET, PUT и DELETE.
- PUT и DELETE проходят без кэширования. После успешной записи фильтр автоматически сбрасывает URL, а URL совпадает с путём маршрута, включая `prefix`.
- Для файлов (`File`) работает только слой валидаторов и заголовков: ответы 304, `Cache-Control`, `Last-Modified`. Запись в память делается только для маленьких файлов и для `Embedded_fs` (`String`, `Dynamic`).
- Предлагаю небольшую правку `Dir.ml` как отдельный шаг, потому что это изменение поведения существующего модуля:
  - использовать `ETag.evaluate` вместо сравнения строк;
  - добавить `Last-Modified`;
  - исправить инвертированное сравнение для `If-Modified-Since`;
  - отдавать `ETag`, `Cache-Control` и `Vary` на 304;
  - убрать некорректный `Age`.
  - `public,no-cache` остаётся поведением по умолчанию. Для долгого TTL используется `Override` в политике CacheFilter.
- Если правку Dir не делать, CacheFilter всё равно работает: он перезаписывает `Age` и дополняет 304 данными из записи.

### 2.2 Camlzip

- Порядок: **CacheFilter снаружи, Camlzip внутри.** Для этого `compose_cross camlzip cache`.
  - Кэшируется уже сжатое представление.
  - Ключ содержит нормализованный `Accept-Encoding`.
  - Клиент без `deflate` получает несжатый вариант отдельной записью.
- Минус: на MISS нужно прочитать целиком сжатый `Stream`. Тап из 1.4 с лимитом размера это решает.
- Альтернатива «кэш внутри, до сжатия» не подходит. Раннее возвращение ответа при HIT пропустит сжатие внешним фильтром.
- Как следствие, `ETag` для сжатого и несжатого варианта разные. Это правильно по RFC.

### 2.3 Сессии и аутентификация

- Политика по умолчанию: запросы с `Cookie` или `Authorization` не обслуживаются из кэша и не сохраняются.
- Ответы с `Set-Cookie` или `Cache-Control: private` не сохраняются.
- `Session.filter` по умолчанию добавляет `Set-Cookie` на каждый ответ, поэтому такие маршруты кэшем не покрываются. Это ожидаемо.
- Для публичных страниц с гостевой сессией есть явный флаг `ignore_cookies:true` вместе с политикой `Override {public=true}`, но только для маршрутов без персонализации.
- Для приватных ресурсов фильтр может сам добавлять `Cache-Control: private` (браузерный кэш, но не общий) при политике `Override {public=false}`.
- CacheFilter должен быть самым внешним. Иначе при HIT сессионная проверка пропускается.

### 2.4 Server и маршруты

- Фильтр вешается на конкретный маршрут через `?filter`. Один общий `ResponseCache.t` создаётся один раз и разделяется между маршрутами и доменами.
- `rules` и `Bypass` решают задачи «политика на маршрут» и «исключить маршрут».

### 2.5 Раннее возвращение ответа

Нужен способ вернуть ответ из фильтра, не вызывая хендлер. Варианты:
- **A. Без правок ядра.** Бросить `Headers.Bad_req(code, body, headers, [])`.
  - Сервер сам превратит его в `Response.make_raw`.
  - Недостаток: `Server.ml:319` логирует тело целиком («not 200 status: … %s»), а семантика «ошибка для 200» вводит в заблуждение.
- **B. Рекомендую.** Добавить в `Route.ml` исключение `Filter.Reply of Response.t` и в `Server.handle_client_` один `with`-случай рядом с `Bad_req`.
  - Вынести логику `resp` (лог, `Connection: close`) в общую функцию.
  - Это минимальная правка ядра, существующие тесты она не затрагивает. Нужно перечисление в `Route.mli` и `Simple_httpd.mli`.
- Ограничение для обоих вариантов: внешние фильтры не успеют обработать такой ответ. Поэтому CacheFilter должен быть самым внешним.

## 3. Потокобезопасность (OCaml 5 domains)

- **Основа.** Шарды `Atomic.t` с иммутабельным состоянием (`Map` и индекс тегов) и обновление через `Util.update_atomic`.
  - Блокировок нет, значит нет эффектов внутри критической секции.
  - Нет блокировки домена, нет eventfd и нет зависимости от планировщика.
  - Это допускается ТЗ («Atomic модули OCaml 5»).
- **Чтение (HIT).** Один `Atomic.get`, поиск в `Map` и `Atomic.set` для `last_access`. Состояние при HIT не переписывается.
- **Запись.** Один CAS на шард: добавление записи, пересчёт байтов и вытеснение вместе. Состояние всегда согласовано: индекс тегов и `bytes` обновляются в той же замене, что и записи.
- **Вытеснение.** Приблизительный LRU по `last_access`. Выбор жертвы проходит по шарду, O(n) только при превышении лимита. Лимит делится между шардами: `max_bytes / shards`. Поэтому `max_entry_bytes` не должен превышать лимит шарда.
- **Статистика.** Счётчики на `Atomic.t` (`incr`), снимок `entries` и `bytes` берётся из состояния.
- **Данные записей.** Только неизменяемые `string`, списки и записи. Никаких `Hashtbl`, `Buffer` и `Bytes`, видимых из нескольких доменов. Тап-буфер принадлежит одному запросу, а в кэш уходит `Buffer.contents`.
- **Запасной вариант.** Если CAS окажется узким местом, можно взять `Stdlib.Mutex` на шард (без эффектов внутри). Решение принимаем по бенчмарку.
- **Не делаем (за рамками).** Склейка одинаковых одновременных MISS (single-flight) и stale-while-revalidate: им нужны блокирующие ожидания внутри планировщика.
- **Замечание вне задачи.** В `Dir.vfs_of_dir` есть общий для доменов `Hashtbl` (`read_file`, `cache`) без синхронизации. Это существующая гонка, и мы её не трогаем.

## 4. Подводные камни и конфликты

1. **Порядок фильтров.** CacheFilter должен быть самым внешним, а `compose_embrace` его ломает. Покрыть тестом на композицию.
2. **Ранний ответ обходит внутренние фильтры.** Это сессии, cookies и сжатие. Отсюда правила обхода кэша для запросов с Cookie и Authorization.
3. **`Vary`.**
   - Camlzip и Dir не ставят `Vary: Accept-Encoding`, и фильтр обязан добавить его сам.
   - `Vary: Cookie` не читается через `Request.get_header`.
   - Закрытый enum заголовков: неизвестные имена в `Vary` означают «не кэшировать».
   - Разбор имени заголовка делается через `Headers.parse` на `Input.of_string`.
4. **Dir.**
   - Его `no-cache` и `public,no-cache` не дают долгоживущего кэша без `Override`.
   - Его 304 бедный на заголовки.
   - Неверный `Age`, а инвертированное сравнение IMS скрыто отсутствием `Last-Modified`.
   - Один фильтр навешен и на PUT/DELETE.
   - Тела `File` используют общий fd (`post`/`close`): нельзя читать или терять их без закрытия.
5. **Потоки.** Тап должен сохранять `Response.post` и `close`, иначе утекут fd и `at_close`-ячейки. Чанковые ответы без `size` должны ограничиваться лимитом.
6. **Пустое тело.** `make_raw ""` даёт `Void` без `Content-Length`. При HIT из пустой записи нужно явно ставить `Content-Length: 0`.
7. **HEAD** приходит через дерево GET. Хранить только ответы на GET, а HEAD отдавать из них. `Response.output_` сам отбросит тело.
8. **Ответы-исключения.** `fail_raise` проходит мимо response-фильтра, поэтому негативное кэширование хендлерных 404 недоступно.
9. **Host.** Заголовок `Host` приходит от клиента. Он входит в ключ, значит можно раздуть число ключей. Нужны лимиты `max_entries` и не кэшировать ответы, зависящие от `Host` (например, редиректы Dir с `Location` из `Host`).
10. **Даты.**
    - `Util.date_to_epoch` понимает только IMF-fixdate, использует `mktime` и зависит от `TZ=UTC`.
    - Миллисекундные `mtime` нужно округлять вниз до секунд.
    - Неверная дата в `Expires` означает «истёк».
11. **DoS через `Cache-Control: no-cache` в запросе.** Клиент может отключать кэш. Нужен флаг `honor_request_cc`, по умолчанию разумный.
12. **Память.** Лимиты `max_bytes`, `max_entries`, `max_entry_bytes` и число вариантов на ключ.
13. **`Async.Mutex`.** В тестах без сервера непригоден (см. п. 8 раздела 0).
14. **Сборка.**
    - Все файлы надо добавить в `Simple_httpd.ml` и `Simple_httpd.mli`.
    - В публичном mli `Response.t` абстрактен, значит API кэша не должно раскрывать запись `Response.t`.
    - `Response.t` внутри библиотеки (в `CacheFilter`) используется как запись.
    - Флаги: `-safe-string -warn-error -a+8`.
    - Всё собирается только в WSL.

## 5. Порядок работ и проверка

0. В WSL выполнить базовый прогон `dune build && dune runtest` до любых правок.
1. `CacheControl` и `ETag` (чистые функции) вместе с mli. Затем `X-Cache` в `compile_headers_common.ml`.
2. `ResponseCache` (шарды, TTL, вытеснение, теги, glob, статистика).
3. Решение по раннему ответу (2.5), затем `CacheFilter` (HIT, MISS, 304, тап для Stream).
4. Правка `Dir` (по согласованию) и интеграция с `Camlzip`.
5. Регистрация в `Simple_httpd.ml` и `Simple_httpd.mli`, `Changes.md`, документация в `doc/`.
6. `examples/caching.ml` и запись в `examples/dune`: статические файлы через Dir, динамическая страница с TTL, маршрут инвалидации, эндпоинт статистики.
7. `tests/cache_tests.ml` и запись в `tests/dune`:
   - **Unit-тесты:**
     - парсинг и генерация `Cache-Control`, граничные случаи (дубликаты, кавычки, мусор);
     - `ETag`: weak/strong, списки, `*`, порядок условий RFC 9110 §13.2.2;
     - TTL с подменой часов;
     - лимит размера и вытеснение;
     - инвалидация по URL, glob и тегу;
     - `Vary`.
   - **Domain-safety:** `Domain.spawn` N доменов, параллельные `add`/`find`/`invalidate`. Проверяем, что `bytes <= max`, нет исключений, счётчики сходятся.
   - **Интеграционные тесты:**
     - исполняемый тест запускает собранный `examples/caching.exe` на отдельном порту и ходит по сокетам;
     - проверяет сценарий MISS, HIT, 304 по `If-None-Match` и `If-Modified-Since`, `Age`, `X-Cache`, `Vary` с сжатием, обход при `Cookie`/`Authorization`, инвалидацию после PUT;
     - `(locks /port)`, `(enabled_if (= %{system} "linux"))` и `(package simple_httpd)`, как у существующих тестов;
     - сравнение с RFC 9111 (обновление RFC 7234) оформляется как набор проверок на конкретных кейсах.
8. Финальная проверка: `dune build` и `dune runtest` в WSL, существующие тесты не должны сломаться.

## 6. Что нужно от вас (Ответы утверждены)

1. **Раннее возвращение ответа:** Выбираем **вариант B** (добавление исключения `Filter.Reply` в `Route.ml` и `Server.ml`). Это чище и правильнее, чем использовать `Bad_req`.
2. **Правка `Dir`:** **Да, правим**. Нужно исправить логику `If-Modified-Since`, добавить `Last-Modified` и починить 304 ответ.
3. **Кэшируемость `Stream`:** **Да, включаем** через тап. Без этого кэширование динамических страниц работать не будет.
4. **Синхронизация:** **Да, используем `Atomic`** и шарды. `Async.Mutex` точно не подходит.
5. **Ревалидация:** Сделаем базовую ревалидацию через 304 (условный запрос к хендлеру), но без сложного фонового `stale-while-revalidate`.