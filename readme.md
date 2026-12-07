# PROJECT: LOCK IN - GAMIFIED PRODUCTIVITY WEB APP

## 1. PROJECT OVERVIEW

Build a premium, modern, fully functional productivity web application called **Lock In**.

Lock In is a gamified productivity and time-tracking platform designed to make working more engaging, rewarding, and motivating.

The main concept is to combine:
- A professional productivity dashboard.
- A flexible work session timer.
- An XP and leveling system.
- Achievements and unlockable rewards.
- Daily streaks and weekly goals.
- A productivity calendar.
- Advanced statistics and analytics.
- Projects and personal objectives.
- Reminders and customizable settings.

The experience should feel like a combination of Linear, Raycast, Notion, and a premium RPG progression system.

The application must feel polished, immersive, intuitive, and enjoyable to use.

IMPORTANT: Build a real functional application, not just a static UI mockup. All main buttons, navigation items, timers, forms, charts, progress indicators, and interactions must work.

## 2. DESIGN SYSTEM AND VISUAL IDENTITY

Create a premium minimalist interface with a strong visual identity.

Default theme: Dark mode.

Color palette:
- Main background: #101114
- Secondary background: #191A21
- Card background: #1D1E27
- Primary accent: #F5F5F5
- Secondary accent: #B8B8BD
- Success: #22C55E
- Warning: #F59E0B
- Primary text: #F5F5F7
- Secondary text: #92929D
- Borders: subtle dark gray.

Design requirements:
- Minimalist and clean interface.
- Modern typography such as Inter or Geist.
- Rounded cards and subtle borders.
- Soft shadows and restrained gradients.
- Smooth transitions and micro-interactions.
- Elegant progress bars.
- Beautiful data visualizations.
- Consistent spacing and alignment.
- Avoid unnecessary visual clutter.
- Use Lucide icons.
- Use a consistent design language across every page.

The application must also support a complete Light Mode.

## 3. APPLICATION LAYOUT

Create a responsive application with a left sidebar and a main content area.

SIDEBAR NAVIGATION:

1. Dashboard
2. Focus Timer
3. Calendar
4. Projects
5. Achievements
6. Statistics
7. Daily Quests
8. Settings

At the bottom of the sidebar:
- User profile.
- Current level.
- XP progress bar.
- Settings shortcut.

The sidebar should be collapsible.

On mobile, replace the sidebar with an elegant responsive navigation menu.

## 4. DASHBOARD

The dashboard is the main overview of the user's productivity.

At the top, display:
- Personalized greeting.
- Current date.
- Current level and XP.
- Current daily streak.

Create the following dashboard cards:

### Today's Focus
- Total work time today.
- Daily work goal.
- Percentage of completion.
- Visual progress bar.

### Weekly Goal
- Total hours worked this week.
- Weekly target.
- Remaining hours.
- Percentage of completion.
- Weekly progress visualization.

### Current Streak
- Current consecutive working days.
- Longest streak record.
- Small calendar showing the last seven days.

### XP and Level
- Current level.
- Total XP.
- XP required for next level.
- Animated progress bar.

### Recent Achievements
Display the latest unlocked achievements with their icons, rarity, and unlock dates.

### Weekly Activity Chart
Display work hours for each day of the current week.

### Quick Actions
- Start Focus Session.
- Create Project.
- View Calendar.
- View Statistics.

### Next Milestone
Show the next achievement or reward the user can unlock and the remaining progress needed.

Make the dashboard visually balanced and customizable.

## 5. FOCUS TIMER

This is the core functionality of the application.

Build a beautiful and immersive timer interface.

Provide three modes:

### Stopwatch Mode
- Count upward from zero.
- User starts and stops whenever they want.
- Track the exact duration.
- Allow pausing and resuming.

### Pomodoro Mode
- Default: 25 minutes of work.
- Default short break: 5 minutes.
- Default long break: 15 minutes.
- Configurable durations.
- Automatically transition between work and break sessions if enabled.

### Custom Timer
- Let users define their own work duration.
- Support hours and minutes.
- Allow sessions of any reasonable duration.

TIMER CONTROLS:
- Start.
- Pause.
- Resume.
- Stop.
- Reset.

When the user stops a session:
1. Calculate the exact work duration.
2. Save the completed session.
3. Ask the user to confirm or discard the session.
4. Award XP based on the time worked.
5. Update daily and weekly statistics.
6. Update the streak if applicable.
7. Check for newly unlocked achievements.
8. Update project progress if a project was selected.

Each session should optionally have:
- A session title.
- A selected project.
- A category.
- Personal notes.

Use a reliable time calculation based on timestamps, not simply incrementing a counter every second. The timer must remain accurate when the browser tab is inactive or refreshed.

Prevent accidental loss of an active session by persisting its start timestamp and state.

Show a beautiful completion screen with:
- Total time worked.
- XP earned.
- Level progress.
- Achievements unlocked.
- Streak status.
- Project progress.

Add subtle celebration animations when rewards are earned.

## 6. GAMIFICATION SYSTEM

Build a complete progression system.

### XP SYSTEM

Default reward:
- 1 minute of focused work = approximately 1.67 XP.
- 1 hour = 100 XP.

Allow XP multipliers for:
- Completing daily quests.
- Reaching weekly goals.
- Maintaining streaks.
- Unlocking special milestones.

Avoid awarding XP for paused time, discarded sessions, or break periods.

### LEVEL SYSTEM

Create a progressive leveling system.

Each level should require more XP than the previous level.

Display:
- Current level.
- Total XP.
- XP needed for next level.
- Level progression animation.

Create unique titles for levels:
- Beginner.
- Apprentice.
- Focused.
- Dedicated.
- Disciplined.
- Expert.
- Productivity Master.
- Legendary Worker.

### ACHIEVEMENTS

Create an achievement collection with categories:

TIME MILESTONES:
- First Hour: 1 hour worked.
- Getting Serious: 10 hours.
- Dedicated: 25 hours.
- Work Machine: 50 hours.
- Century Club: 100 hours.
- Master of Time: 500 hours.
- Legendary: 1000 hours.

STREAK ACHIEVEMENTS:
- First Steps: 1 day streak.
- Consistent: 3 days.
- Unstoppable: 7 days.
- Iron Discipline: 14 days.
- Legendary Consistency: 30 days.
- Immovable: 100 days.

SESSION ACHIEVEMENTS:
- Deep Focus: 1-hour session.
- Marathon: 2-hour session.
- Extreme Focus: 3-hour session.
- No Distractions: complete a session without pausing.

SPECIAL ACHIEVEMENTS:
- Early Bird: work before 8 AM.
- Night Owl: work after 10 PM.
- Weekend Warrior: work on Saturday or Sunday.
- Perfect Week: reach the weekly goal.
- Quest Master: complete 10 daily quests.

Each achievement must have:
- Name.
- Description.
- Icon.
- Rarity: Common, Rare, Epic, Legendary.
- Unlock condition.
- XP reward.
- Locked/unlocked status.
- Unlock date.

Create a visually attractive achievements gallery with locked and unlocked states.

### REWARDS AND MILESTONES

Create rewards for cumulative work milestones.

Examples:
- 5 hours: First Reward.
- 10 hours: Bronze Badge.
- 25 hours: Silver Badge.
- 50 hours: Gold Badge.
- 100 hours: Legendary Badge.
- 250 hours: Elite Title.
- 500 hours: Master Title.

Rewards can include:
- Badges.
- Titles.
- Profile customization.
- Themes.
- Special visual effects.

### STREAK SYSTEM

Track consecutive days with at least one qualifying completed work session.

Display:
- Current streak.
- Longest streak.
- Weekly activity calendar.
- Monthly activity heatmap.

A streak should only be updated according to the user's local calendar date.

Optionally introduce streak protection tokens earned through milestones. Make the rules transparent and avoid unfairly breaking a streak because of timezone changes.

## 7. WEEKLY AND DAILY GOALS

Allow users to configure:

- Daily work target.
- Weekly work target.
- Preferred working days.
- Minimum qualifying time for a productive day.

Examples:
- Daily target: 4 hours.
- Weekly target: 25 hours.

Display:
- Goal progress.
- Remaining time.
- Estimated daily target needed to reach the weekly goal.
- Previous weeks' performance.

Award bonus XP when weekly goals are completed.

Allow users to modify their goals at any time without modifying historical data.

## 8. CALENDAR

Create a complete productivity calendar.

Features:
- Monthly view.
- Weekly view.
- Daily detail view.
- Navigation between months and weeks.
- Visual indicators for productive days.
- Total work time per day.
- Completed sessions.
- Daily goal status.
- Scheduled reminders.

Clicking a day should open a detail panel containing:
- Total hours.
- List of sessions.
- Associated projects.
- XP earned.
- Achievements unlocked.

Use a GitHub-style activity heatmap as an additional visualization.

## 9. PROJECT MANAGEMENT

Allow users to create and manage projects.

Each project should contain:
- Project name.
- Description.
- Color.
- Icon.
- Target work hours.
- Total time invested.
- Progress percentage.
- Creation date.
- Optional deadline.
- Active/completed status.

Users can associate focus sessions with projects.

Display project-specific statistics and progress.

Allow users to archive, edit, and delete projects.

Create an attractive project overview with cards and progress indicators.

## 10. DAILY QUESTS

Build a daily mission system.

Generate a selection of daily quests based on user activity.

Examples:
- Work for 60 minutes today.
- Complete 2 focus sessions.
- Work for 3 hours.
- Complete one Pomodoro cycle.
- Work on a specific project for 45 minutes.
- Reach your daily goal.

Each quest should have:
- Title.
- Description.
- Progress.
- XP reward.
- Completion status.

Reset daily quests according to the user's local date.

Prevent duplicate reward claims.

## 11. STATISTICS AND ANALYTICS

Create a dedicated statistics page.

Include:

OVERVIEW:
- Total lifetime work hours.
- Total sessions.
- Average daily work time.
- Average session duration.
- Current streak.
- Longest streak.

CHARTS:
- Daily work hours.
- Weekly work hours.
- Monthly work hours.
- Productivity trends.
- Hours by project.
- Hours by category.
- Session duration distribution.

PERSONAL RECORDS:
- Longest session.
- Most productive day.
- Most productive week.
- Most productive month.
- Highest number of sessions in one day.

Provide filters:
- Last 7 days.
- Last 30 days.
- Last 90 days.
- Last 12 months.
- All time.

All charts must use real session data.

## 12. REMINDERS AND NOTIFICATIONS

Create a notification center.

Support reminders for:
- Daily focus goals.
- Starting a work session.
- Maintaining a streak.
- Upcoming scheduled sessions.
- Taking breaks.
- Weekly goal progress.

Allow users to:
- Create reminders.
- Edit reminders.
- Delete reminders.
- Enable or disable notifications.

Use browser notifications when permission is granted and the application supports them.

Do not claim a reminder will work when the browser is closed unless a real backend notification mechanism is implemented.

## 13. SESSION JOURNAL

After each completed session, allow the user to optionally write:

- What did I accomplish?
- What did I learn?
- What should I do next?
- How focused was I? (1–5 rating)

Display previous journal entries in a dedicated history view.

## 14. SETTINGS

Create a comprehensive settings page.

PROFILE:
- Username.
- Avatar.
- Email.
- Personal preferences.

APPEARANCE:
- Dark mode.
- Light mode.
- Accent color.
- Compact or comfortable layout.

TIMER:
- Default timer mode.
- Pomodoro durations.
- Automatic breaks.
- Timer sound.
- Countdown preferences.

GOALS:
- Daily goal.
- Weekly goal.
- Working days.
- Minimum qualifying session duration.

GAMIFICATION:
- XP notifications.
- Achievement animations.
- Sound effects.
- Streak reminders.

NOTIFICATIONS:
- Browser notifications.
- Daily reminders.
- Weekly summaries.

DATA:
- Export statistics as CSV.
- Export session history.
- Account data management.

## 15. USER EXPERIENCE AND INTERACTIONS

The application must feel responsive and rewarding.

Add:
- Smooth page transitions.
- Hover states.
- Animated progress bars.
- Achievement unlock animations.
- XP gain notifications.
- Level-up celebration.
- Confirmation dialogs for destructive actions.
- Loading states.
- Empty states.
- Helpful tooltips.

Use clear visual feedback after every important action.

Never leave buttons or navigation elements non-functional.

## 16. TECHNICAL ARCHITECTURE

Use a modern, maintainable stack:

- React.
- TypeScript.
- Tailwind CSS.
- A reusable component architecture.
- Lucide icons.
- Recharts for analytics.
- Supabase for authentication and persistent database storage.

Create proper database structures for:
- Users.
- User settings.
- Work sessions.
- Projects.
- Achievements.
- Unlocked achievements.
- XP transactions.
- Daily quests.
- Weekly goals.
- Reminders.
- Journal entries.

Implement authentication and user-specific data isolation.

Use database security policies such as Supabase Row Level Security.

Make sure all calculations are consistent and historical data is preserved.

Use server-side validation for important reward calculations where possible to prevent duplicate XP claims.

Accounts are required for app access. Supabase authentication and data storage must be configured before deployment.

## 17. IMPORTANT DEVELOPMENT PRIORITIES

Prioritize development in this order:

1. Core application layout and visual design.
2. Functional focus timer.
3. Work session persistence and history.
4. XP and leveling system.
5. Daily and weekly goals.
6. Dashboard with real data.
7. Achievements and streaks.
8. Calendar.
9. Projects.
10. Statistics.
11. Daily quests.
12. Reminders.
13. Settings and customization.

Do not sacrifice functionality for visual effects.

Do not use fake hardcoded statistics once real data exists.

Ensure that every page works with empty, partial, and populated user data.

The final result should feel like a polished productivity product.

**FINAL OBJECTIVE: Create an addictive but healthy productivity experience where users are motivated to work consistently, track their progress, achieve milestones, and build long-term discipline.**

## DEPLOYMENT: NETLIFY AND SUPABASE

The app is a static site. Netlify serves the files in this folder. Supabase provides email/password accounts, cross-device data sync, and the public leaderboard.

1. Create a Supabase project if you do not already have one.
2. For a new project, run `supabase/schema.sql` in the Supabase SQL Editor. For an existing project, run migrations in order: `20261109_gamification_profiles.sql` if it has not already succeeded, then `20261110_social_profiles.sql`, `20261111_public_progress_cosmetics.sql`, `20261112_frames_proof_reactions.sql`, and `20261113_public_evidence_lifetime_activity.sql`, followed by `20261114_unlimited_proof_gallery.sql` and `20261115_language_partners_xp.sql`, then `20261116_presence_account_deletion.sql`, `20261117_level_progression_rebalance.sql`, and `20261118_linear_level_frames.sql`. Do not run the full schema on an existing project.
3. In Supabase Realtime settings, disable public channel access so private presence channels use their row-level security policies. If you already applied migration `20261116`, run its updated file again to replace the earlier presence policies.
4. Copy the project URL and its public anon/publishable key into `supabase-config.js`.
5. In Supabase Authentication URL settings, set the Site URL to the Netlify site URL. Add that URL to the allowed redirect URLs. Add your local development URL if you use one.
6. Deploy this folder on Netlify. If the Git repository contains its parent folder, set the Netlify base directory to `Productivity`. Its `netlify.toml` publishes the current folder.

Accounts are required. Profiles, levels, goals, best records, and profile photos are visible to signed-in members. New sessions are published to member activity by default; turn off “Publish sessions by default” in Settings to keep future session details private. Proof stays private unless its owner checks “Share my proof too.” Email addresses and unshared session details remain private.

The key in `supabase-config.js` is a public browser key. Never put a Supabase service-role key in the site. The SQL schema enables row-level security for account data and exposes only aggregated leaderboard results.



## Social features

For an existing project, run `20261110_social_profiles.sql` after the gamification profile migration, then `20261111_public_progress_cosmetics.sql`, `20261112_frames_proof_reactions.sql`, `20261113_public_evidence_lifetime_activity.sql`, `20261114_unlimited_proof_gallery.sql`, and `20261115_language_partners_xp.sql`, then `20261116_presence_account_deletion.sql`, `20261117_level_progression_rebalance.sql`, and `20261118_linear_level_frames.sql`. The `20261111` migration exposes daily activity summaries, earned achievements, and featured cosmetics to signed-in members. The `20261112` migration adds private photo evidence, realtime friend-request events, and reactions. The `20261113` migration makes the activity tracker cover the account's full lifetime and adds optional public proof for shared sessions. Public proof photos are copied into a separate public bucket only after the owner opts in; the original evidence remains private. The `20261114` migration removes the five-photo cap and enables the proof gallery to hold all attached photos. The `20261115` migration supports multiple focus partners, publishes session descriptions, and awards share XP once per session. The `20261116` migration enables private realtime presence between accepted friends. The `20261117` migration introduced level 500 and the expanded frame range. The `20261118` migration sets one linear cost of 256 XP per level, recalculates existing member levels, and keeps level 500 as the cap. At the reported 3,419 XP, the recalculated level is 14. The profile customizer lets members browse all 100 earned-at-five-level intervals and preview locked frames with their own photo; only unlocked frames can be equipped.

The social features use authenticated Supabase RPCs and row-level security. No service-role key is used in the browser.

Account deletion uses the Netlify Function at `/api/delete-account`. In Netlify, configure the server-side environment variables `SUPABASE_URL`, `SUPABASE_ANON_KEY` (or `SUPABASE_PUBLISHABLE_KEY`), and `SUPABASE_SERVICE_ROLE_KEY`. Keep the service-role key out of `supabase-config.js` and all browser code. The function verifies the caller, removes their objects through the Storage API, then deletes their Auth account. Presence is visible to accepted friends; “working” means the focus timer is actively running.
