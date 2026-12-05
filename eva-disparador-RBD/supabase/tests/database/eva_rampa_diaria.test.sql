begin;
select plan(8);

select is(
  (select enabled from private.eva_feature_flag_defaults where flag_key = 'eva.daily_dispatch_ramp'),
  false,
  'daily dispatch ramp is created disabled'
);
select is(
  (select config->>'startingColdTarget' from private.eva_feature_flag_defaults where flag_key = 'eva.daily_dispatch_ramp'),
  '1000',
  'daily ramp starts at one thousand cold sends'
);
select is(
  private.eva_daily_dispatch_ramp_decide(null, 0, 0, 0, 0, 0)->>'nextColdTarget',
  '1000',
  'first day holds the initial target'
);
select is(
  private.eva_daily_dispatch_ramp_decide(1000, 1, 100, 9, 100, 0)->>'nextColdTarget',
  '1200',
  'healthy mature cohort increases the target by twenty percent'
);
select is(
  private.eva_daily_dispatch_ramp_decide(1000, 2, 100, 9, 100, 0)->>'reason',
  'blocked_rate',
  'exactly two percent blocks an increase'
);
select is(
  private.eva_daily_dispatch_ramp_decide(1000, 1, 100, 8, 100, 0)->>'reason',
  'reply_rate',
  'exactly eight percent replies does not qualify'
);
select is(
  private.eva_daily_dispatch_ramp_decide(1000, 1, 100, 9, 99, 0)->>'reason',
  'sample_insufficient',
  'an immature sample holds the target'
);
select is(
  private.eva_daily_dispatch_ramp_decide(1000, 1, 100, 9, 100, 1)->>'reason',
  'priority_queue',
  'a stuck hot-lead queue holds the target'
);

select * from finish();
rollback;
