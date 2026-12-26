-- Usage: @asqlmon12 <sql_id> <minutes>
-- CPU: #, non-CPU: +
-- Bar width: 50 characters = 100% of total SQL activity

set verify off
set heading on
set linesize 720
set pagesize 50000
set tab off
set trimspool on
set sqlblanklines on

col fphv              for 9999999990
col phv               for 9999999990
col id                for 9999
col parent_id         for 9999          heading "Par|ID"
col operation         for a60
col object_name       for a32

col samples           for 999999990     heading "Samples|Total"
col cpu_samples       for 999999990     heading "Samples|CPU"
col wait_samples      for 999999990     heading "Samples|Wait"
col samples_pct       for 990.00        heading "Samples|Total %"
col cpu_samples_pct   for 990.00        heading "Samples|CPU %"
col wait_samples_pct  for 990.00        heading "Samples|Wait %"
col samples_bar       for a50           heading "Samples distribution"

col ash_time_s        for 99999990.000  heading "ASH|Time(s)"
col ash_cpu_s         for 99999990.000  heading "ASH|CPU(s)"
col ash_wait_s        for 99999990.000  heading "ASH|Wait(s)"
col ash_pct           for 990.00        heading "ASH|Total %"
col ash_cpu_pct       for 990.00        heading "ASH|CPU %"
col ash_wait_pct      for 990.00        heading "ASH|Wait %"
col ash_bar           for a50           heading "ASH time distribution"

col tm_db_s           for 99999990.000  heading "TM|DB(s)"
col tm_cpu_s          for 99999990.000  heading "TM|CPU(s)"
col tm_non_cpu_s      for 99999990.000  heading "TM|NonCPU(s)"
col tm_pct            for 990.00        heading "TM|Total %"
col tm_cpu_pct        for 990.00        heading "TM|CPU %"
col tm_non_cpu_pct    for 990.00        heading "TM|NonCPU %"
col tm_bar            for a50           heading "Time model distribution"

col samples_pct_fphv  for 990.00        heading "Samples|% FPHV"
col samples_pct_phv   for 990.00        heading "Samples|% PHV"
col ash_pct_phv       for 990.00        heading "ASH|% PHV"
col tm_pct_phv        for 990.00        heading "TM|% PHV"
col phv_pct           for 990.00        heading "PHV|Total %"

col cardinality       for 999999999999  heading "Cardinality"
col cost              for 999999999999
col access_predicates for a60 word_wrapped
col filter_predicates for a60 word_wrapped
col plan_source       for a6            heading "Plan|Source"

col parent_id         noprint;
col plan_source       noprint;
with
ash_agg as (
    select
         a.sql_full_plan_hash_value as fphv
        ,a.sql_plan_hash_value      as phv
        ,a.sql_plan_line_id         as line_id
        ,max(a.sql_plan_operation)  as operation
        ,max(a.sql_plan_options)    as options

        -- Unweighted ASH samples:
        ,count(*) as samples
        ,count(case when a.session_state = 'ON CPU' then 1 end)
            as cpu_samples

        -- Weighted ASH samples:
        ,sum(a.usecs_per_row) as ash_time
        ,sum(case when a.session_state = 'ON CPU'
                  then a.usecs_per_row
                  else 0
             end) as ash_cpu_time

        -- Time model deltas:
        ,sum(a.tm_delta_db_time)  as tm_db_time
        ,sum(a.tm_delta_cpu_time) as tm_cpu_time

    from gv$active_session_history a
    where a.sql_id = '&1'
      and a.is_sqlid_current = 'Y'
      and a.sample_time >= systimestamp - numtodsinterval(&2,'MINUTE')
    group by
         a.sql_full_plan_hash_value
        ,a.sql_plan_hash_value
        ,a.sql_plan_line_id
)
,plan_keys as (
    select distinct fphv
    from ash_agg
    where fphv <> 0
)
,plan_cursors as (
    -- Pick any child cursor per FPHV.
    -- PHV and ASH child numbers are irrelevant here.
    select
         p.inst_id
        ,p.sql_id
        ,p.child_address
        ,p.full_plan_hash_value as fphv
        ,row_number() over(
             partition by p.full_plan_hash_value
             order by p.inst_id, p.child_address
         ) as rn
    from gv$sql_plan p
    where p.sql_id = '&1'
      and p.id = 0
      and p.full_plan_hash_value in (
          select fphv from plan_keys
      )
)
,full_plans as (
    select
         c.fphv
        ,p.id as line_id
        ,p.parent_id
        ,p.depth
        ,p.position
        ,p.operation
        ,p.options
        ,p.object_owner
        ,p.object_name
        ,p.cardinality
        ,p.cost
        ,p.access_predicates
        ,p.filter_predicates
    from plan_cursors c
         join gv$sql_plan p
           on p.inst_id              = c.inst_id
          and p.sql_id               = c.sql_id
          and p.child_address        = c.child_address
          and p.full_plan_hash_value = c.fphv
    where c.rn = 1
)
,combined as (
    select
         coalesce(p.fphv, a.fphv)           as fphv
        ,a.phv
        ,coalesce(p.line_id, a.line_id)     as line_id
        ,p.parent_id
        ,p.depth
        ,p.position
        ,coalesce(p.operation,a.operation) as operation
        ,coalesce(p.options,a.options)     as options
        ,p.object_owner
        ,p.object_name
        ,p.cardinality
        ,p.cost
        ,p.access_predicates
        ,p.filter_predicates
        ,case when p.fphv is not null
              then 'CURSOR'
              else 'ASH'
         end as plan_source

        ,nvl(a.samples,0)       as samples
        ,nvl(a.cpu_samples,0)   as cpu_samples
        ,nvl(a.ash_time,0)      as ash_time
        ,nvl(a.ash_cpu_time,0)  as ash_cpu_time
        ,nvl(a.tm_db_time,0)    as tm_db_time
        ,nvl(a.tm_cpu_time,0)   as tm_cpu_time

    from full_plans p
         full outer join ash_agg a
           on a.fphv    = p.fphv
          and a.line_id = p.line_id
)
,totals as (
    select
         c.*
        ,samples  - cpu_samples   as wait_samples
        ,ash_time - ash_cpu_time  as ash_wait_time
        ,tm_db_time - tm_cpu_time as tm_non_cpu_time

        -- Global SQL_ID totals:
        ,sum(samples)    over() as total_samples
        ,sum(ash_time)   over() as total_ash_time
        ,sum(tm_db_time) over() as total_tm_db_time

        -- Full adaptive plan totals:
        ,sum(samples) over(partition by fphv)
            as fphv_samples

        -- Resolved plan totals:
        ,sum(samples)    over(partition by fphv,phv) as phv_samples
        ,sum(ash_time)   over(partition by fphv,phv) as phv_ash_time
        ,sum(tm_db_time) over(partition by fphv,phv) as phv_tm_db_time

    from combined c
)
,metrics as (
    select
         t.*

        -- Unweighted sample percentages:
        ,100 * samples     / nullif(total_samples,0) as samples_pct
        ,100 * cpu_samples / nullif(total_samples,0) as cpu_samples_pct
        ,100 * wait_samples/ nullif(total_samples,0) as wait_samples_pct

        -- Weighted ASH percentages:
        ,100 * ash_time     / nullif(total_ash_time,0) as ash_pct
        ,100 * ash_cpu_time / nullif(total_ash_time,0) as ash_cpu_pct
        ,100 * ash_wait_time/ nullif(total_ash_time,0) as ash_wait_pct

        -- Time model percentages:
        ,100 * tm_db_time     / nullif(total_tm_db_time,0) as tm_pct
        ,100 * tm_cpu_time    / nullif(total_tm_db_time,0) as tm_cpu_pct
        ,100 * tm_non_cpu_time/ nullif(total_tm_db_time,0) as tm_non_cpu_pct

        -- Relative contribution within plans:
        ,100 * samples   / nullif(fphv_samples,0)   as samples_pct_fphv
        ,100 * samples   / nullif(phv_samples,0)    as samples_pct_phv
        ,100 * ash_time  / nullif(phv_ash_time,0)   as ash_pct_phv
        ,100 * tm_db_time/ nullif(phv_tm_db_time,0) as tm_pct_phv

        -- Contribution of the entire resolved plan:
        ,100 * phv_samples / nullif(total_samples,0) as phv_pct

    from totals t
)
,bars as (
    select
         m.*

        -- 50 characters = 100%:
        ,round(samples_pct    / 2) as samples_len
        ,round(cpu_samples_pct/ 2) as samples_cpu_len
        ,round(ash_pct        / 2) as ash_len
        ,round(ash_cpu_pct    / 2) as ash_cpu_len
        ,round(tm_pct         / 2) as tm_len
        ,round(tm_cpu_pct     / 2) as tm_cpu_len

    from metrics m
)
select
     fphv
    ,phv
    ,line_id as id
    ,parent_id
    ,lpad(' ',nvl(depth,0)*2)
        || nvl(operation,'[UNKNOWN]')
        || case when options is not null then ' '||options end
        as operation
    ,object_name

    -- Sample counts:
    ,samples
    ,cpu_samples
    ,wait_samples

    -- Sample percentages:
    ,round(samples_pct,2)      as samples_pct
    ,round(cpu_samples_pct,2)  as cpu_samples_pct
    ,round(wait_samples_pct,2) as wait_samples_pct
    ,rpad('#',greatest(0,samples_cpu_len),'#')
        || rpad('+',greatest(0,samples_len-samples_cpu_len),'+')
        as samples_bar

    -- Weighted ASH time:
    ,round(ash_time     / 1e6,3) as ash_time_s
    ,round(ash_cpu_time / 1e6,3) as ash_cpu_s
    ,round(ash_wait_time/ 1e6,3) as ash_wait_s
    ,round(ash_pct,2)            as ash_pct
    ,round(ash_cpu_pct,2)        as ash_cpu_pct
    ,round(ash_wait_pct,2)       as ash_wait_pct
    ,rpad('#',greatest(0,ash_cpu_len),'#')
        || rpad('+',greatest(0,ash_len-ash_cpu_len),'+')
        as ash_bar

    -- Time model deltas:
    ,round(tm_db_time     / 1e6,3) as tm_db_s
    ,round(tm_cpu_time    / 1e6,3) as tm_cpu_s
    ,round(tm_non_cpu_time/ 1e6,3) as tm_non_cpu_s
    ,round(tm_pct,2)              as tm_pct
    ,round(tm_cpu_pct,2)          as tm_cpu_pct
    ,round(tm_non_cpu_pct,2)      as tm_non_cpu_pct
    ,rpad('#',greatest(0,least(tm_len,tm_cpu_len)),'#')
        || rpad('+',greatest(0,tm_len-greatest(0,tm_cpu_len)),'+')
        as tm_bar

    -- Plan-relative percentages:
    ,round(samples_pct_fphv,2) as samples_pct_fphv
    ,round(samples_pct_phv,2)  as samples_pct_phv
    ,round(ash_pct_phv,2)      as ash_pct_phv
    ,round(tm_pct_phv,2)       as tm_pct_phv
    ,round(phv_pct,2)          as phv_pct

    -- Optimizer estimates and predicates:
    ,cardinality
    ,cost
    ,access_predicates
    ,filter_predicates
    ,plan_source

from bars
order by
     fphv    nulls last
    ,line_id nulls last
    ,phv     nulls last
;

col fphv              clear;
col phv               clear;
col id                clear;
col parent_id         clear;
col operation         clear;
col object_name       clear;

col samples           clear;
col cpu_samples       clear;
col wait_samples      clear;
col samples_pct       clear;
col cpu_samples_pct   clear;
col wait_samples_pct  clear;
col samples_bar       clear;

col ash_time_s        clear;
col ash_cpu_s         clear;
col ash_wait_s        clear;
col ash_pct           clear;
col ash_cpu_pct       clear;
col ash_wait_pct      clear;
col ash_bar           clear;

col tm_db_s           clear;
col tm_cpu_s          clear;
col tm_non_cpu_s      clear;
col tm_pct            clear;
col tm_cpu_pct        clear;
col tm_non_cpu_pct    clear;
col tm_bar            clear;

col samples_pct_fphv  clear;
col samples_pct_phv   clear;
col ash_pct_phv       clear;
col tm_pct_phv        clear;
col phv_pct           clear;

col cardinality       clear;
col cost              clear;
col access_predicates clear;
col filter_predicates clear;
col plan_source       clear;
