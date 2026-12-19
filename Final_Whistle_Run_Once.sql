-- FINAL WHISTLE | MySQL Server 8.0.18 or newer
-- Run this entire file once in your MySQL80 connection (port 3307).
-- Open it in Workbench and click the first lightning bolt with no text selected.
-- This creates final_whistle, loads the demo, and produces screenshot results.
-- SS4 is an intentional error. Run its query separately after this file completes.


-- Final Whistle | MySQL 8.0.18+ | Import once into a fresh schema.
CREATE DATABASE IF NOT EXISTS final_whistle
    CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE final_whistle;

CREATE TABLE teams (
    team_id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    team_name VARCHAR(100) NOT NULL UNIQUE
) ENGINE=InnoDB;

CREATE TABLE players (
    player_id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    player_name VARCHAR(100) NOT NULL
) ENGINE=InnoDB;

CREATE TABLE matches (
    match_id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    home_team_id INT UNSIGNED NOT NULL,
    away_team_id INT UNSIGNED NOT NULL,
    kickoff_at DATETIME NOT NULL,
    CONSTRAINT fk_matches_home FOREIGN KEY (home_team_id) REFERENCES teams (team_id),
    CONSTRAINT fk_matches_away FOREIGN KEY (away_team_id) REFERENCES teams (team_id),
    CONSTRAINT ck_matches_distinct CHECK (home_team_id <> away_team_id)
) ENGINE=InnoDB;

CREATE TABLE match_squad (
    match_id BIGINT UNSIGNED NOT NULL,
    player_id INT UNSIGNED NOT NULL,
    side ENUM('HOME','AWAY') NOT NULL,
    shirt_number TINYINT UNSIGNED NOT NULL,
    is_starter BOOLEAN NOT NULL,
    PRIMARY KEY (match_id, player_id),
    UNIQUE KEY uq_squad_shirt (match_id, side, shirt_number),
    CONSTRAINT fk_squad_match FOREIGN KEY (match_id) REFERENCES matches (match_id),
    CONSTRAINT fk_squad_player FOREIGN KEY (player_id) REFERENCES players (player_id),
    CONSTRAINT ck_squad_shirt CHECK (shirt_number BETWEEN 1 AND 99),
    CONSTRAINT ck_squad_starter CHECK (is_starter IN (0,1))
) ENGINE=InnoDB;

CREATE TABLE match_events (
    match_id BIGINT UNSIGNED NOT NULL,
    event_sequence INT UNSIGNED NOT NULL,
    elapsed_second INT UNSIGNED NOT NULL,
    event_type ENUM('GOAL','SUBSTITUTION','RED_CARD','GOAL_OVERTURNED') NOT NULL,
    player_id INT UNSIGNED,
    incoming_player_id INT UNSIGNED,
    overturned_goal_sequence INT UNSIGNED,
    PRIMARY KEY (match_id, event_sequence),
    UNIQUE KEY uq_events_overturn (match_id, overturned_goal_sequence),
    KEY ix_events_clock (match_id, elapsed_second, event_sequence),
    CONSTRAINT fk_events_match FOREIGN KEY (match_id) REFERENCES matches (match_id),
    CONSTRAINT fk_events_actor FOREIGN KEY (match_id, player_id) REFERENCES match_squad (match_id, player_id),
    CONSTRAINT fk_events_incoming FOREIGN KEY (match_id, incoming_player_id) REFERENCES match_squad (match_id, player_id),
    CONSTRAINT fk_events_goal FOREIGN KEY (match_id, overturned_goal_sequence) REFERENCES match_events (match_id, event_sequence),
    CONSTRAINT ck_events_shape CHECK (
        (event_type IN ('GOAL','RED_CARD') AND player_id IS NOT NULL
            AND incoming_player_id IS NULL AND overturned_goal_sequence IS NULL)
        OR (event_type = 'SUBSTITUTION' AND player_id IS NOT NULL AND incoming_player_id IS NOT NULL
            AND incoming_player_id <> player_id AND overturned_goal_sequence IS NULL)
        OR (event_type = 'GOAL_OVERTURNED' AND player_id IS NULL AND incoming_player_id IS NULL
            AND overturned_goal_sequence IS NOT NULL AND overturned_goal_sequence < event_sequence)
    )
) ENGINE=InnoDB;

CREATE VIEW v_match_timeline AS
SELECT e.match_id, e.event_sequence, e.elapsed_second, e.event_type,
       s.side, p.player_name, incoming.player_name AS incoming_player_name,
       e.overturned_goal_sequence
FROM match_events AS e
LEFT JOIN match_events AS g
    ON g.match_id = e.match_id AND g.event_sequence = e.overturned_goal_sequence
LEFT JOIN match_squad AS s
    ON s.match_id = e.match_id AND s.player_id = COALESCE(e.player_id, g.player_id)
LEFT JOIN players AS p ON p.player_id = s.player_id
LEFT JOIN players AS incoming ON incoming.player_id = e.incoming_player_id;

DELIMITER $$

-- Call at the top level. The match-row lock serializes writes for this match.
CREATE PROCEDURE record_event(
    IN p_match BIGINT UNSIGNED,
    IN p_second INT,
    IN p_type VARCHAR(24),
    IN p_player INT UNSIGNED,
    IN p_incoming INT UNSIGNED,
    IN p_goal_sequence INT UNSIGNED
)
BEGIN
    DECLARE v_match BIGINT UNSIGNED DEFAULT NULL;
    DECLARE v_latest INT UNSIGNED DEFAULT 0;
    DECLARE v_second INT UNSIGNED DEFAULT 0;
    DECLARE v_actor_side VARCHAR(4) DEFAULT NULL;
    DECLARE v_incoming_side VARCHAR(4) DEFAULT NULL;
    DECLARE v_active BOOLEAN DEFAULT FALSE;
    DECLARE v_unused_sub BOOLEAN DEFAULT FALSE;
    DECLARE v_valid_goal BOOLEAN DEFAULT FALSE;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;
    SELECT match_id INTO v_match FROM matches WHERE match_id = p_match FOR UPDATE;
    IF v_match IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Match does not exist';
    END IF;
    IF p_second IS NULL OR p_second < 0 OR p_type IS NULL OR
       p_type NOT IN ('GOAL','SUBSTITUTION','RED_CARD','GOAL_OVERTURNED') THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid event type or time';
    END IF;

    SELECT COALESCE(MAX(event_sequence),0), COALESCE(MAX(elapsed_second),0)
      INTO v_latest, v_second
      FROM match_events WHERE match_id = p_match;
    IF p_second < v_second THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Events must be appended in chronological order';
    END IF;

    IF p_type = 'GOAL_OVERTURNED' THEN
        IF p_player IS NOT NULL OR p_incoming IS NOT NULL OR p_goal_sequence IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'A review must reference only its original goal';
        END IF;
        SELECT EXISTS (
            SELECT 1 FROM match_events AS g
            WHERE g.match_id = p_match AND g.event_sequence = p_goal_sequence AND g.event_type = 'GOAL'
        ) AND NOT EXISTS (
            SELECT 1 FROM match_events WHERE match_id = p_match AND overturned_goal_sequence = p_goal_sequence
        ) INTO v_valid_goal;
        IF NOT v_valid_goal THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Goal does not exist or was already overturned';
        END IF;
    ELSE
        IF p_player IS NULL OR p_goal_sequence IS NOT NULL
           OR (p_type = 'SUBSTITUTION' AND p_incoming IS NULL)
           OR (p_type <> 'SUBSTITUTION' AND p_incoming IS NOT NULL) THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid player fields for event type';
        END IF;

        SELECT MAX(side), EXISTS (
            SELECT 1 FROM match_squad AS s
            WHERE s.match_id = p_match AND s.player_id = p_player
              AND (s.is_starter OR EXISTS (
                SELECT 1 FROM match_events AS e
                WHERE e.match_id = p_match AND e.incoming_player_id = p_player
              ))
              AND NOT EXISTS (
                SELECT 1 FROM match_events AS e
                WHERE e.match_id = p_match AND e.player_id = p_player
                  AND e.event_type IN ('SUBSTITUTION','RED_CARD')
              )
        ) INTO v_actor_side, v_active
        FROM match_squad WHERE match_id = p_match AND player_id = p_player;

        IF NOT v_active THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Player is not on the pitch';
        END IF;
        IF p_type = 'SUBSTITUTION' THEN
            SELECT MAX(side), COALESCE(MAX(NOT is_starter),FALSE) AND NOT EXISTS (
                SELECT 1 FROM match_events WHERE match_id = p_match AND incoming_player_id = p_incoming
            ) INTO v_incoming_side, v_unused_sub
            FROM match_squad WHERE match_id = p_match AND player_id = p_incoming;

            IF NOT v_unused_sub OR v_incoming_side <> v_actor_side THEN
                SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Incoming player must be an unused teammate';
            END IF;
        END IF;
    END IF;

    INSERT INTO match_events
        (match_id, event_sequence, elapsed_second, event_type, player_id, incoming_player_id, overturned_goal_sequence)
    VALUES (p_match, v_latest + 1, p_second, p_type, p_player, p_incoming, p_goal_sequence);
    COMMIT;
END$$

CREATE PROCEDURE record_goal(IN p_match BIGINT UNSIGNED, IN p_second INT, IN p_player INT UNSIGNED)
BEGIN
    CALL record_event(p_match, p_second, 'GOAL', p_player, NULL, NULL);
END$$

-- p_through_sequence = NULL includes every event at the requested second.
CREATE PROCEDURE match_snapshot(
    IN p_match BIGINT UNSIGNED,
    IN p_second INT,
    IN p_through_sequence INT UNSIGNED
)
BEGIN
    DECLARE v_match BIGINT UNSIGNED DEFAULT NULL;
    DECLARE v_cutoff INT UNSIGNED DEFAULT 0;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION WITH CONSISTENT SNAPSHOT, READ ONLY;
    IF p_second IS NULL OR p_second < 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid snapshot time';
    END IF;
    SELECT match_id INTO v_match FROM matches WHERE match_id = p_match;
    IF v_match IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Match does not exist';
    END IF;
    SELECT COALESCE(MAX(event_sequence),0) INTO v_cutoff
    FROM match_events
    WHERE match_id = p_match
      AND (elapsed_second < p_second OR (
          elapsed_second = p_second AND (p_through_sequence IS NULL OR event_sequence <= p_through_sequence)
      ));

    SELECT p_match AS match_id, p_second AS elapsed_second, v_cutoff AS through_event,
           COALESCE(SUM(side = 'HOME'),0) AS home_score,
           COALESCE(SUM(side = 'AWAY'),0) AS away_score
    FROM match_events AS goal
    JOIN match_squad AS scorer ON scorer.match_id = goal.match_id AND scorer.player_id = goal.player_id
    WHERE goal.match_id = p_match AND goal.event_type = 'GOAL' AND goal.event_sequence <= v_cutoff
      AND NOT EXISTS (
          SELECT 1 FROM match_events AS review
          WHERE review.match_id = p_match AND review.overturned_goal_sequence = goal.event_sequence
            AND review.event_sequence <= v_cutoff
      );

    SELECT squad.side, squad.shirt_number, player.player_name
    FROM match_squad AS squad
    JOIN players AS player ON player.player_id = squad.player_id
    WHERE squad.match_id = p_match
      AND (squad.is_starter OR EXISTS (
          SELECT 1 FROM match_events AS e
          WHERE e.match_id = p_match AND e.incoming_player_id = squad.player_id AND e.event_sequence <= v_cutoff
      ))
      AND NOT EXISTS (
          SELECT 1 FROM match_events AS e
          WHERE e.match_id = p_match AND e.player_id = squad.player_id AND e.event_sequence <= v_cutoff
            AND e.event_type IN ('SUBSTITUTION','RED_CARD')
      )
    ORDER BY squad.side, squad.shirt_number;
    COMMIT;
END$$

DELIMITER ;

-- Run once after final_whistle.sql against empty tables.
USE final_whistle;
START TRANSACTION;
INSERT INTO teams (team_id, team_name) VALUES (1,'North Campus'),(2,'South Campus');
INSERT INTO players (player_id, player_name) VALUES
    (1,'Rakib'),
    (2,'Arif'),
    (3,'Mahin'),
    (4,'Rafi'),
    (5,'Adnan'),
    (6,'Sami'),
    (7,'Imran'),
    (8,'Nabil'),
    (9,'Tanvir'),
    (10,'Sajid'),
    (11,'Zahid'),
    (12,'Siam'),
    (13,'Hasan'),
    (14,'Farhan'),
    (15,'Jamil'),
    (16,'Kamal'),
    (17,'Nayeem'),
    (18,'Ratul'),
    (19,'Saif'),
    (20,'Nafis'),
    (21,'Yasin'),
    (22,'Tuhin'),
    (23,'Rashed'),
    (24,'Shuvo');
INSERT INTO matches (match_id, home_team_id, away_team_id, kickoff_at)
VALUES (1,1,2,'2026-12-12 15:00:00');
INSERT INTO match_squad (match_id, player_id, side, shirt_number, is_starter) VALUES
    (1,1,'HOME',1,1),
    (1,2,'HOME',2,1),
    (1,3,'HOME',3,1),
    (1,4,'HOME',4,1),
    (1,5,'HOME',5,1),
    (1,6,'HOME',6,1),
    (1,7,'HOME',7,1),
    (1,8,'HOME',8,1),
    (1,9,'HOME',9,1),
    (1,10,'HOME',10,1),
    (1,11,'HOME',11,1),
    (1,12,'HOME',12,0),
    (1,13,'AWAY',1,1),
    (1,14,'AWAY',2,1),
    (1,15,'AWAY',3,1),
    (1,16,'AWAY',4,1),
    (1,17,'AWAY',5,1),
    (1,18,'AWAY',6,1),
    (1,19,'AWAY',7,1),
    (1,20,'AWAY',8,1),
    (1,21,'AWAY',9,1),
    (1,22,'AWAY',10,1),
    (1,23,'AWAY',11,1),
    (1,24,'AWAY',12,0);
COMMIT;

CALL record_event(1, 3600, 'SUBSTITUTION', 1, 12, NULL);
CALL record_goal(1, 4020, 12);
CALL record_event(1, 4140, 'GOAL_OVERTURNED', NULL, NULL, 2);
CALL record_event(1, 4440, 'RED_CARD', 14, NULL, NULL);
CALL record_goal(1, 5040, 13);

-- SS1 | All five events.
SELECT * FROM v_match_timeline WHERE match_id = 1 ORDER BY event_sequence;

-- SS2 | Click the score result: home 1, away 0.
CALL match_snapshot(1, 4020, NULL);

-- SS3 | Click the score result: home 0, away 0.
CALL match_snapshot(1, 4140, NULL);


-- Run in one MySQL 8.0.18+ connection after importing the schema.
USE final_whistle;
DROP TEMPORARY TABLE IF EXISTS benchmark_match_events;
CREATE TEMPORARY TABLE benchmark_match_events (
    fixture_id INT NOT NULL PRIMARY KEY,
    match_id INT NOT NULL,
    event_sequence INT NOT NULL,
    elapsed_second INT NOT NULL,
    event_type VARCHAR(20) NOT NULL,
    KEY ix_match_sequence (match_id, event_sequence)
) ENGINE=InnoDB;

INSERT INTO benchmark_match_events
WITH digits AS (
    SELECT 0 AS d UNION ALL SELECT 1 UNION ALL SELECT 2 UNION ALL SELECT 3 UNION ALL SELECT 4
    UNION ALL SELECT 5 UNION ALL SELECT 6 UNION ALL SELECT 7 UNION ALL SELECT 8 UNION ALL SELECT 9
), numbers AS (
    SELECT a.d + b.d*10 + c.d*100 + d.d*1000 + e.d*10000 AS n
    FROM digits a CROSS JOIN digits b CROSS JOIN digits c CROSS JOIN digits d CROSS JOIN digits e
)
SELECT n + 1, MOD(n,1000) + 1, FLOOR(n/1000) + 1, (FLOOR(n/1000) + 1) * 60,
       CASE MOD(FLOOR(n/1000),3)
           WHEN 0 THEN 'GOAL' WHEN 1 THEN 'SUBSTITUTION' ELSE 'RED_CARD'
       END
FROM numbers ORDER BY n;

-- The fixture records 1,000 different match IDs with 100 rows each.
-- 70 synthetic events are at or before the 70-minute cutoff for match 42.
SELECT COUNT(*) AS fixture_rows, COUNT(DISTINCT match_id) AS fixture_matches FROM benchmark_match_events;

-- SS5 | Look for Table scan in the EXPLAIN result.
SELECT 'Baseline. Composite index excluded' AS scenario;
EXPLAIN ANALYZE
SELECT event_sequence, elapsed_second, event_type
FROM benchmark_match_events IGNORE INDEX (ix_match_sequence)
WHERE match_id = 42 AND event_sequence <= 70 ORDER BY event_sequence;

-- SS6 | Look for Index range scan in the EXPLAIN result.
SELECT 'Indexed. Composite index available' AS scenario;
EXPLAIN ANALYZE
SELECT event_sequence, elapsed_second, event_type
FROM benchmark_match_events
WHERE match_id = 42 AND event_sequence <= 70 ORDER BY event_sequence;

SELECT COUNT(*) AS baseline_rows FROM benchmark_match_events IGNORE INDEX (ix_match_sequence)
WHERE match_id = 42 AND event_sequence <= 70;
SELECT COUNT(*) AS indexed_rows FROM benchmark_match_events
WHERE match_id = 42 AND event_sequence <= 70;

-- SS4 | Open a new query tab and paste this line without the leading comment:
-- CALL final_whistle.record_goal(1, 5100, 1);
-- Expected Action Output: Player is not on the pitch.

