-- Drop the Apple Calendar meeting-load columns from log.daily_context (no longer collected
-- or used as an ML signal). ml_daily_features selected them, so it is rebuilt without them.
drop view log.ml_daily_features;

alter table log.daily_context
  drop column meeting_count,
  drop column meeting_minutes,
  drop column late_meeting_minutes,
  drop column first_meeting_hour,
  drop column last_meeting_hour;

create view log.ml_daily_features with (security_invoker = true) as
WITH hm AS (
  SELECT health_metrics.day,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'basal_kcal') AS basal_kcal,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'respiratory_rate') AS respiratory_rate,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'spo2_avg') AS spo2_avg,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'wrist_temp_f') AS wrist_temp_f,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'sleep_rem_min') AS sleep_rem_min,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'sleep_deep_min') AS sleep_deep_min,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'sleep_core_min') AS sleep_core_min,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'sleep_awake_min') AS sleep_awake_min,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'sleep_bedtime_hour') AS sleep_bedtime_hour,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'sleep_wake_hour') AS sleep_wake_hour,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'daylight_min') AS daylight_min,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'hr_recovery_1min_bpm') AS hr_recovery_1min_bpm,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'walking_hr_avg') AS walking_hr_avg,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'running_speed_mph') AS running_speed_mph,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'running_power_w') AS running_power_w,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'dietary_caffeine_mg') AS dietary_caffeine_mg,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'dietary_sodium_mg') AS dietary_sodium_mg,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'dietary_sugar_g') AS dietary_sugar_g,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'alcohol_drinks') AS alcohol_drinks,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'whoop_hrv_rmssd_ms') AS whoop_hrv_rmssd_ms,
    max(health_metrics.value) FILTER (WHERE health_metrics.metric = 'whoop_stress') AS whoop_stress
  FROM log.health_metrics
  GROUP BY health_metrics.day
), wt AS (
  SELECT (weights.measured_at AT TIME ZONE 'America/Chicago')::date AS day,
    round(avg(weights.weight_lb), 2) AS weight_lb
  FROM log.weights
  GROUP BY ((weights.measured_at AT TIME ZONE 'America/Chicago')::date)
), comp AS (
  SELECT (measurements.measured_at AT TIME ZONE 'America/Chicago')::date AS day,
    max(measurements.value) FILTER (WHERE measurements.metric = 'body_fat_pct') AS body_fat_pct,
    max(measurements.value) FILTER (WHERE measurements.metric = 'lean_mass_lb') AS lean_mass_lb
  FROM log.measurements
  GROUP BY ((measurements.measured_at AT TIME ZONE 'America/Chicago')::date)
), office AS (
  SELECT (office_visits.arrived_at AT TIME ZONE 'America/Chicago')::date AS day,
    sum(COALESCE(office_visits.minutes, 0))::integer AS office_minutes
  FROM log.office_visits
  GROUP BY ((office_visits.arrived_at AT TIME ZONE 'America/Chicago')::date)
), gym AS (
  SELECT (gym_visits.arrived_at AT TIME ZONE 'America/Chicago')::date AS day,
    sum(COALESCE(gym_visits.minutes, 0))::integer AS gym_minutes
  FROM log.gym_visits
  GROUP BY ((gym_visits.arrived_at AT TIME ZONE 'America/Chicago')::date)
), se AS (
  SELECT side_effects.recorded_on AS day,
    count(*)::integer AS side_effect_count,
    max(side_effects.severity) AS max_side_effect_severity
  FROM log.side_effects
  GROUP BY side_effects.recorded_on
)
SELECT h.day,
  EXTRACT(dow FROM h.day)::integer AS day_of_week,
  h.steps, h.distance_mi, h.active_kcal, h.exercise_min, h.stand_hours, h.resting_hr, h.hrv_ms, h.vo2max,
  h.sleep_hours, h.sleep_hr, h.sedentary_hr, h.hr_min, h.hr_max,
  wt.weight_lb, comp.body_fat_pct, comp.lean_mass_lb,
  hm.basal_kcal, hm.respiratory_rate, hm.spo2_avg, hm.wrist_temp_f, hm.sleep_rem_min, hm.sleep_deep_min,
  hm.sleep_core_min, hm.sleep_awake_min, hm.sleep_bedtime_hour, hm.sleep_wake_hour, hm.daylight_min,
  hm.hr_recovery_1min_bpm, hm.walking_hr_avg, hm.running_speed_mph, hm.running_power_w,
  hm.dietary_caffeine_mg, hm.dietary_sodium_mg, hm.dietary_sugar_g, hm.alcohol_drinks,
  hm.whoop_hrv_rmssd_ms, hm.whoop_stress,
  ew.meal_count, ew.calories AS meal_calories, ew.protein_g AS meal_protein_g, ew.carbs_g AS meal_carbs_g,
  ew.fat_g AS meal_fat_g, ew.fiber_g AS meal_fiber_g, ew.first_meal_hour, ew.last_meal_hour,
  ew.eating_window_hours, ew.overnight_fast_hours, ew.late_calories, ew.protein_per_1000_kcal,
  g.days_since_last_dose, g.last_compound, g.last_dose_mg, g.est_serum_mg,
  tl.workout_count, tl.workout_minutes, tl.raw_load, tl.acute_load_7d, tl.chronic_load_28d, tl.acwr,
  c.temp_max_f, c.temp_min_f, c.temp_mean_f, c.humidity_mean_pct, c.precip_in, c.wind_max_mph,
  c.pressure_mean_hpa, c.pressure_delta_24h_hpa,
  ci.food_noise, ci.energy, ci.mood, ci.sleep_quality,
  o.day IS NOT NULL AS office_day, COALESCE(o.office_minutes, 0) AS office_minutes,
  gm.day IS NOT NULL AS gym_day, COALESCE(gm.gym_minutes, 0) AS gym_minutes,
  COALESCE(se.side_effect_count, 0) AS side_effect_count, se.max_side_effect_severity
FROM log.daily_health h
  LEFT JOIN hm ON hm.day = h.day
  LEFT JOIN wt ON wt.day = h.day
  LEFT JOIN comp ON comp.day = h.day
  LEFT JOIN log.daily_eating_window ew ON ew.day = h.day
  LEFT JOIN log.daily_glp1_level g ON g.day = h.day
  LEFT JOIN log.daily_training_load tl ON tl.day = h.day
  LEFT JOIN log.daily_context c ON c.day = h.day
  LEFT JOIN log.checkins ci ON ci.day = h.day
  LEFT JOIN office o ON o.day = h.day
  LEFT JOIN gym gm ON gm.day = h.day
  LEFT JOIN se ON se.day = h.day;

revoke all on log.ml_daily_features from public, anon, authenticated;
grant select, insert, update, delete, truncate, references, trigger on log.ml_daily_features to service_role;
