-- phpMyAdmin SQL Dump
-- version 5.2.1
-- https://www.phpmyadmin.net/
--
-- Host: 127.0.0.1:3307
-- Generation Time: Dec 08, 2026 at 11:19 AM
-- Server version: 10.4.32-MariaDB
-- PHP Version: 8.2.12

SET SQL_MODE = "NO_AUTO_VALUE_ON_ZERO";
START TRANSACTION;
SET time_zone = "+00:00";


/*!40101 SET @OLD_CHARACTER_SET_CLIENT=@@CHARACTER_SET_CLIENT */;
/*!40101 SET @OLD_CHARACTER_SET_RESULTS=@@CHARACTER_SET_RESULTS */;
/*!40101 SET @OLD_COLLATION_CONNECTION=@@COLLATION_CONNECTION */;
/*!40101 SET NAMES utf8mb4 */;

--
-- Database: `harvest_house`
--
CREATE DATABASE IF NOT EXISTS `harvest_house` DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
USE `harvest_house`;

DELIMITER $$
--
-- Procedures
--
CREATE DEFINER=`root`@`localhost` PROCEDURE `sp_encode_grade` (IN `p_enroll_id` INT, IN `p_prelim` DECIMAL(5,2), IN `p_midterm` DECIMAL(5,2), IN `p_final_exam` DECIMAL(5,2), IN `p_teacher_id` INT)   BEGIN
    DECLARE v_found INT;
    DECLARE v_owner INT;

    SELECT COUNT(*), MAX(s.teacher_id) INTO v_found, v_owner
    FROM Enrollment e
    JOIN Section s ON s.section_id = e.section_id
    WHERE e.enroll_id = p_enroll_id;

    IF v_found = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Enrollment record not found.';
    END IF;

    IF p_teacher_id IS NOT NULL AND (v_owner IS NULL OR v_owner <> p_teacher_id) THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'Not allowed: you can only encode grades for your own sections.';
    END IF;

    UPDATE Grade
    SET prelim = p_prelim, midterm = p_midterm, final_exam = p_final_exam
    WHERE enroll_id = p_enroll_id;

    SELECT grade_id, enroll_id, prelim, midterm, final_exam, final_grade, remarks
    FROM Grade WHERE enroll_id = p_enroll_id;
END$$

CREATE DEFINER=`root`@`localhost` PROCEDURE `sp_finalize_enrollment` (IN `p_student_id` INT, IN `p_section_id` INT, IN `p_school_year` VARCHAR(20), IN `p_semester` VARCHAR(20))   BEGIN
    IF NOT EXISTS (SELECT 1 FROM Student WHERE student_id = p_student_id) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Student not found.';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM Section WHERE section_id = p_section_id) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Section not found.';
    END IF;

    CALL txn_enroll_student(p_student_id, p_section_id, p_school_year, p_semester);
END$$

CREATE DEFINER=`root`@`localhost` PROCEDURE `sp_generate_report_card` (IN `p_student_id` INT, IN `p_school_year` VARCHAR(20), IN `p_semester` VARCHAR(20))   BEGIN
    SELECT *
    FROM (
        SELECT 0 AS sort_order, sub.subject_code, sub.description, sub.units,
               CONCAT(t.first_name, ' ', t.last_name) AS teacher,
               g.prelim, g.midterm, g.final_exam, g.final_grade, g.remarks
        FROM Enrollment e
        JOIN Section sec ON sec.section_id = e.section_id
        JOIN Subject sub ON sub.subject_id = sec.subject_id
        LEFT JOIN Teacher t ON t.teacher_id = sec.teacher_id
        LEFT JOIN Grade g ON g.enroll_id = e.enroll_id
        WHERE e.student_id = p_student_id
          AND e.school_year = p_school_year
          AND e.semester = p_semester

        UNION ALL

        SELECT 1, 'GENERAL AVERAGE', NULL, SUM(sub.units), NULL,
               NULL, NULL, NULL,
               ROUND(AVG(g.final_grade), 2),
               IF(COUNT(g.final_grade) < COUNT(*), 'Incomplete', fn_get_remarks(ROUND(AVG(g.final_grade), 2)))
        FROM Enrollment e
        JOIN Section sec ON sec.section_id = e.section_id
        JOIN Subject sub ON sub.subject_id = sec.subject_id
        LEFT JOIN Grade g ON g.enroll_id = e.enroll_id
        WHERE e.student_id = p_student_id
          AND e.school_year = p_school_year
          AND e.semester = p_semester
        HAVING COUNT(*) > 0
    ) AS report_card
    ORDER BY sort_order, subject_code;
END$$

CREATE DEFINER=`root`@`localhost` PROCEDURE `txn_enroll_student` (IN `p_student_id` INT, IN `p_section_id` INT, IN `p_school_year` VARCHAR(20), IN `p_semester` VARCHAR(20))   BEGIN
    DECLARE v_enroll_id INT;
    DECLARE v_active INT;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;

    INSERT INTO Enrollment (student_id, section_id, school_year, semester)
    VALUES (p_student_id, p_section_id, p_school_year, p_semester);
    SET v_enroll_id = LAST_INSERT_ID();

    INSERT INTO Grade (enroll_id) VALUES (v_enroll_id);

    INSERT INTO AuditLog (table_name, action_type, record_id, details)
    VALUES ('Enrollment', 'INSERT', v_enroll_id,
            CONCAT('Student ', p_student_id, ' enrolled in section ', p_section_id,
                   ' (', p_school_year, ', ', p_semester, ')'));

    SELECT u.is_active INTO v_active
    FROM Student s JOIN UserAccount u ON u.user_id = s.user_id
    WHERE s.student_id = p_student_id;

    IF v_active = 0 THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'Enrollment cancelled: student account is inactive.';
    END IF;

    COMMIT;

    SELECT v_enroll_id AS enroll_id, 'Enrollment successful' AS message;
END$$

CREATE DEFINER=`root`@`localhost` PROCEDURE `txn_register_student` (IN `p_username` VARCHAR(50), IN `p_password_hash` VARCHAR(255), IN `p_first_name` VARCHAR(50), IN `p_last_name` VARCHAR(50), IN `p_email` VARCHAR(100), IN `p_contact_no` VARCHAR(20), IN `p_address` TEXT)   BEGIN
    DECLARE v_user_id INT;
    DECLARE v_student_id INT;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;

    INSERT INTO UserAccount (username, password_hash, role)
    VALUES (p_username, p_password_hash, 'Student');
    SET v_user_id = LAST_INSERT_ID();

    INSERT INTO Student (user_id, first_name, last_name, email, contact_no, address)
    VALUES (v_user_id, p_first_name, p_last_name, p_email, p_contact_no, p_address);
    SET v_student_id = LAST_INSERT_ID();

    INSERT INTO AuditLog (table_name, action_type, record_id, details)
    VALUES ('Student', 'INSERT', v_student_id,
            CONCAT('Registered ', p_first_name, ' ', p_last_name, ' (user ', p_username, ')'));

    COMMIT;

    SELECT v_student_id AS student_id, v_user_id AS user_id, 'Registration successful' AS message;
END$$

CREATE DEFINER=`root`@`localhost` PROCEDURE `txn_transfer_student` (IN `p_enroll_id` INT, IN `p_new_section_id` INT)   BEGIN
    DECLARE v_student_id  INT;
    DECLARE v_old_section INT;
    DECLARE v_school_year VARCHAR(20);
    DECLARE v_semester    VARCHAR(20);
    DECLARE v_old_subject INT;
    DECLARE v_new_subject INT;
    DECLARE v_new_capacity INT;

    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    START TRANSACTION;

    SELECT student_id, section_id, school_year, semester
    INTO v_student_id, v_old_section, v_school_year, v_semester
    FROM Enrollment
    WHERE enroll_id = p_enroll_id
    FOR UPDATE;

    IF v_student_id IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Transfer failed: enrollment not found.';
    END IF;
    IF v_old_section = p_new_section_id THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Transfer failed: student is already in that section.';
    END IF;

    SELECT subject_id INTO v_old_subject FROM Section WHERE section_id = v_old_section;
    SELECT subject_id, capacity INTO v_new_subject, v_new_capacity
    FROM Section WHERE section_id = p_new_section_id;

    IF v_new_subject IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Transfer failed: target section not found.';
    END IF;
    IF v_old_subject <> v_new_subject THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Transfer failed: sections must be for the same subject.';
    END IF;

    UPDATE Enrollment SET section_id = p_new_section_id WHERE enroll_id = p_enroll_id;

    INSERT INTO AuditLog (table_name, action_type, record_id, details)
    VALUES ('Enrollment', 'UPDATE', p_enroll_id,
            CONCAT('Student ', v_student_id, ' moved from section ', v_old_section,
                   ' to section ', p_new_section_id));

    IF fn_section_enrolled_count(p_new_section_id, v_school_year, v_semester) > v_new_capacity THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Transfer cancelled: target section is full.';
    END IF;

    COMMIT;

    SELECT p_enroll_id AS enroll_id, p_new_section_id AS new_section_id, 'Transfer successful' AS message;
END$$

--
-- Functions
--
CREATE DEFINER=`root`@`localhost` FUNCTION `fn_compute_final_grade` (`p_prelim` DECIMAL(5,2), `p_midterm` DECIMAL(5,2), `p_final_exam` DECIMAL(5,2)) RETURNS DECIMAL(5,2) DETERMINISTIC BEGIN
    IF p_prelim IS NULL OR p_midterm IS NULL OR p_final_exam IS NULL THEN
        RETURN NULL;
    END IF;
    RETURN ROUND((p_prelim + p_midterm + p_final_exam) / 3, 2);
END$$

CREATE DEFINER=`root`@`localhost` FUNCTION `fn_get_remarks` (`p_final_grade` DECIMAL(5,2)) RETURNS VARCHAR(20) CHARSET utf8mb4 COLLATE utf8mb4_unicode_ci DETERMINISTIC BEGIN
    IF p_final_grade IS NULL THEN
        RETURN 'Incomplete';
    ELSEIF p_final_grade >= 75 THEN
        RETURN 'Passed';
    END IF;
    RETURN 'Failed';
END$$

CREATE DEFINER=`root`@`localhost` FUNCTION `fn_section_enrolled_count` (`p_section_id` INT, `p_school_year` VARCHAR(20), `p_semester` VARCHAR(20)) RETURNS INT(11) READS SQL DATA BEGIN
    DECLARE v_count INT;
    SELECT COUNT(*) INTO v_count
    FROM Enrollment
    WHERE section_id = p_section_id
      AND school_year = p_school_year
      AND semester = p_semester;
    RETURN v_count;
END$$

DELIMITER ;

-- --------------------------------------------------------

--
-- Table structure for table `auditlog`
--

CREATE TABLE `auditlog` (
  `audit_id` int(11) NOT NULL,
  `table_name` varchar(50) NOT NULL,
  `action_type` enum('INSERT','UPDATE','DELETE') NOT NULL,
  `record_id` int(11) NOT NULL,
  `details` varchar(255) DEFAULT NULL,
  `performed_at` timestamp NOT NULL DEFAULT current_timestamp()
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

--
-- Dumping data for table `auditlog`
--

INSERT INTO `auditlog` (`audit_id`, `table_name`, `action_type`, `record_id`, `details`, `performed_at`) VALUES
(1, 'Grade', 'UPDATE', 1, 'Final grade NULL -> 85.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(2, 'Grade', 'UPDATE', 2, 'Final grade NULL -> 88.33; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(3, 'Grade', 'UPDATE', 3, 'Final grade NULL -> 90.33; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(4, 'Grade', 'UPDATE', 4, 'Final grade NULL -> 91.33; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(5, 'Grade', 'UPDATE', 6, 'Final grade NULL -> 82.33; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(6, 'Grade', 'UPDATE', 7, 'Final grade NULL -> 83.33; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(7, 'Grade', 'UPDATE', 8, 'Final grade NULL -> 59.33; remarks Incomplete -> Failed', '2026-12-07 05:05:47'),
(8, 'Grade', 'UPDATE', 9, 'Final grade NULL -> 87.33; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(9, 'Grade', 'UPDATE', 10, 'Final grade NULL -> 87.67; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(10, 'Grade', 'UPDATE', 11, 'Final grade NULL -> 85.67; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(11, 'Grade', 'UPDATE', 13, 'Final grade NULL -> 88.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(12, 'Grade', 'UPDATE', 14, 'Final grade NULL -> 85.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(13, 'Grade', 'UPDATE', 15, 'Final grade NULL -> 87.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(14, 'Grade', 'UPDATE', 16, 'Final grade NULL -> 88.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(15, 'Grade', 'UPDATE', 17, 'Final grade NULL -> 59.00; remarks Incomplete -> Failed', '2026-12-07 05:05:47'),
(16, 'Grade', 'UPDATE', 18, 'Final grade NULL -> 87.33; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(17, 'Grade', 'UPDATE', 19, 'Final grade NULL -> 84.33; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(18, 'Grade', 'UPDATE', 21, 'Final grade NULL -> 86.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(19, 'Grade', 'UPDATE', 22, 'Final grade NULL -> 90.67; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(20, 'Grade', 'UPDATE', 23, 'Final grade NULL -> 87.67; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(21, 'Grade', 'UPDATE', 24, 'Final grade NULL -> 91.67; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(22, 'Grade', 'UPDATE', 25, 'Final grade NULL -> 86.67; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(23, 'Grade', 'UPDATE', 26, 'Final grade NULL -> 55.00; remarks Incomplete -> Failed', '2026-12-07 05:05:47'),
(24, 'Grade', 'UPDATE', 27, 'Final grade NULL -> 88.67; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(25, 'Grade', 'UPDATE', 28, 'Final grade NULL -> 91.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(26, 'Grade', 'UPDATE', 29, 'Final grade NULL -> 84.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(27, 'Grade', 'UPDATE', 30, 'Final grade NULL -> 90.33; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(28, 'Grade', 'UPDATE', 31, 'Final grade NULL -> 92.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(29, 'Grade', 'UPDATE', 32, 'Final grade NULL -> 89.33; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(30, 'Grade', 'UPDATE', 34, 'Final grade NULL -> 93.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(31, 'Grade', 'UPDATE', 35, 'Final grade NULL -> 88.67; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(32, 'Grade', 'UPDATE', 36, 'Final grade NULL -> 83.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(33, 'Grade', 'UPDATE', 37, 'Final grade NULL -> 77.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(34, 'Grade', 'UPDATE', 38, 'Final grade NULL -> 65.67; remarks Incomplete -> Failed', '2026-12-07 05:05:47'),
(35, 'Grade', 'UPDATE', 39, 'Final grade NULL -> 86.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(36, 'Grade', 'UPDATE', 40, 'Final grade NULL -> 90.33; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(37, 'Grade', 'UPDATE', 42, 'Final grade NULL -> 92.33; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(38, 'Grade', 'UPDATE', 43, 'Final grade NULL -> 82.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(39, 'Grade', 'UPDATE', 44, 'Final grade NULL -> 85.67; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(40, 'Grade', 'UPDATE', 45, 'Final grade NULL -> 88.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(41, 'Grade', 'UPDATE', 46, 'Final grade NULL -> 89.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(42, 'Grade', 'UPDATE', 47, 'Final grade NULL -> 58.00; remarks Incomplete -> Failed', '2026-12-07 05:05:47'),
(43, 'Grade', 'UPDATE', 48, 'Final grade NULL -> 85.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(44, 'Grade', 'UPDATE', 49, 'Final grade NULL -> 83.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(45, 'Grade', 'UPDATE', 50, 'Final grade NULL -> 80.67; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(46, 'Grade', 'UPDATE', 51, 'Final grade NULL -> 86.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(47, 'Grade', 'UPDATE', 52, 'Final grade NULL -> 88.00; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(48, 'Grade', 'UPDATE', 53, 'Final grade NULL -> 80.67; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(49, 'Grade', 'UPDATE', 54, 'Final grade NULL -> 87.67; remarks Incomplete -> Passed', '2026-12-07 05:05:47'),
(50, 'Grade', 'UPDATE', 5, 'Final grade NULL -> 91.00; remarks Incomplete -> Passed', '2026-12-07 05:08:59'),
(51, 'Student', 'INSERT', 17, 'Registered Karlo Saren (user karlo)', '2026-12-07 05:25:56'),
(52, 'Enrollment', 'INSERT', 55, 'Student 10 enrolled in section 3 (2026-2027, 1st Semester)', '2026-12-08 00:33:22'),
(53, 'Grade', 'UPDATE', 12, 'Final grade NULL -> 87.33; remarks Incomplete -> Passed', '2026-12-08 00:56:21');

-- --------------------------------------------------------

--
-- Table structure for table `enrollment`
--

CREATE TABLE `enrollment` (
  `enroll_id` int(11) NOT NULL,
  `student_id` int(11) NOT NULL,
  `section_id` int(11) NOT NULL,
  `school_year` varchar(20) NOT NULL,
  `semester` enum('1st Semester','2nd Semester') NOT NULL,
  `enrollment_date` date NOT NULL DEFAULT curdate()
) ;

--
-- Dumping data for table `enrollment`
--

INSERT INTO `enrollment` (`enroll_id`, `student_id`, `section_id`, `school_year`, `semester`, `enrollment_date`) VALUES
(1, 1, 1, '2026-2027', '1st Semester', '2026-06-15'),
(2, 1, 2, '2026-2027', '1st Semester', '2026-06-15'),
(3, 1, 3, '2026-2027', '1st Semester', '2026-06-15'),
(4, 2, 1, '2026-2027', '1st Semester', '2026-06-15'),
(5, 2, 2, '2026-2027', '1st Semester', '2026-06-15'),
(6, 2, 3, '2026-2027', '1st Semester', '2026-06-15'),
(7, 3, 1, '2026-2027', '1st Semester', '2026-06-15'),
(8, 3, 2, '2026-2027', '1st Semester', '2026-06-15'),
(9, 3, 3, '2026-2027', '1st Semester', '2026-06-15'),
(10, 4, 1, '2026-2027', '1st Semester', '2026-06-15'),
(11, 4, 2, '2026-2027', '1st Semester', '2026-06-15'),
(12, 4, 3, '2026-2027', '1st Semester', '2026-06-15'),
(13, 5, 12, '2026-2027', '1st Semester', '2026-06-15'),
(14, 5, 11, '2026-2027', '1st Semester', '2026-06-15'),
(15, 5, 4, '2026-2027', '1st Semester', '2026-06-15'),
(16, 6, 12, '2026-2027', '1st Semester', '2026-06-15'),
(17, 6, 11, '2026-2027', '1st Semester', '2026-06-15'),
(18, 6, 4, '2026-2027', '1st Semester', '2026-06-15'),
(19, 7, 12, '2026-2027', '1st Semester', '2026-06-15'),
(20, 7, 11, '2026-2027', '1st Semester', '2026-06-15'),
(21, 7, 5, '2026-2027', '1st Semester', '2026-06-15'),
(22, 8, 4, '2026-2027', '1st Semester', '2026-06-15'),
(23, 8, 5, '2026-2027', '1st Semester', '2026-06-15'),
(24, 8, 6, '2026-2027', '1st Semester', '2026-06-15'),
(25, 9, 4, '2026-2027', '1st Semester', '2026-06-15'),
(26, 9, 5, '2026-2027', '1st Semester', '2026-06-15'),
(27, 9, 6, '2026-2027', '1st Semester', '2026-06-15'),
(28, 10, 6, '2026-2027', '1st Semester', '2026-06-15'),
(29, 10, 12, '2026-2027', '1st Semester', '2026-06-15'),
(30, 10, 11, '2026-2027', '1st Semester', '2026-06-15'),
(31, 11, 7, '2026-2027', '1st Semester', '2026-06-15'),
(32, 11, 8, '2026-2027', '1st Semester', '2026-06-15'),
(33, 11, 9, '2026-2027', '1st Semester', '2026-06-15'),
(34, 11, 10, '2026-2027', '1st Semester', '2026-06-15'),
(35, 12, 7, '2026-2027', '1st Semester', '2026-06-15'),
(36, 12, 8, '2026-2027', '1st Semester', '2026-06-15'),
(37, 12, 9, '2026-2027', '1st Semester', '2026-06-15'),
(38, 12, 10, '2026-2027', '1st Semester', '2026-06-15'),
(39, 13, 7, '2026-2027', '1st Semester', '2026-06-15'),
(40, 13, 8, '2026-2027', '1st Semester', '2026-06-15'),
(41, 13, 9, '2026-2027', '1st Semester', '2026-06-15'),
(42, 13, 10, '2026-2027', '1st Semester', '2026-06-15'),
(43, 14, 7, '2026-2027', '1st Semester', '2026-06-15'),
(44, 14, 8, '2026-2027', '1st Semester', '2026-06-15'),
(45, 14, 9, '2026-2027', '1st Semester', '2026-06-15'),
(46, 15, 7, '2026-2027', '1st Semester', '2026-06-15'),
(47, 15, 8, '2026-2027', '1st Semester', '2026-06-15'),
(48, 15, 9, '2026-2027', '1st Semester', '2026-06-15'),
(49, 11, 1, '2025-2026', '2nd Semester', '2026-01-12'),
(50, 11, 2, '2025-2026', '2nd Semester', '2026-01-12'),
(51, 12, 1, '2025-2026', '2nd Semester', '2026-01-12'),
(52, 12, 2, '2025-2026', '2nd Semester', '2026-01-12'),
(53, 13, 1, '2025-2026', '2nd Semester', '2026-01-12'),
(54, 13, 2, '2025-2026', '2nd Semester', '2026-01-12'),
(55, 10, 3, '2026-2027', '1st Semester', '2026-12-08');

--
-- Triggers `enrollment`
--
DELIMITER $$
CREATE TRIGGER `trg_enrollment_before_insert` BEFORE INSERT ON `enrollment` FOR EACH ROW BEGIN
    DECLARE v_capacity INT;
    SELECT capacity INTO v_capacity
    FROM Section
    WHERE section_id = NEW.section_id;

    IF fn_section_enrolled_count(NEW.section_id, NEW.school_year, NEW.semester) >= v_capacity THEN
        SIGNAL SQLSTATE '45000'
        SET MESSAGE_TEXT = 'Enrollment blocked: section is already full.';
    END IF;
END
$$
DELIMITER ;

-- --------------------------------------------------------

--
-- Table structure for table `grade`
--

CREATE TABLE `grade` (
  `grade_id` int(11) NOT NULL,
  `enroll_id` int(11) NOT NULL,
  `prelim` decimal(5,2) DEFAULT NULL,
  `midterm` decimal(5,2) DEFAULT NULL,
  `final_exam` decimal(5,2) DEFAULT NULL,
  `final_grade` decimal(5,2) DEFAULT NULL,
  `remarks` varchar(20) NOT NULL DEFAULT 'Incomplete'
) ;

--
-- Dumping data for table `grade`
--

INSERT INTO `grade` (`grade_id`, `enroll_id`, `prelim`, `midterm`, `final_exam`, `final_grade`, `remarks`) VALUES
(1, 1, 79.00, 85.00, 91.00, 85.00, 'Passed'),
(2, 2, 92.00, 95.00, 78.00, 88.33, 'Passed'),
(3, 3, 83.00, 94.00, 94.00, 90.33, 'Passed'),
(4, 4, 93.00, 88.00, 93.00, 91.33, 'Passed'),
(5, 5, 93.00, 90.00, 90.00, 91.00, 'Passed'),
(6, 6, 90.00, 82.00, 75.00, 82.33, 'Passed'),
(7, 7, 95.00, 77.00, 78.00, 83.33, 'Passed'),
(8, 8, 59.00, 55.00, 64.00, 59.33, 'Failed'),
(9, 9, 76.00, 96.00, 90.00, 87.33, 'Passed'),
(10, 10, 97.00, 85.00, 81.00, 87.67, 'Passed'),
(11, 11, 88.00, 83.00, 86.00, 85.67, 'Passed'),
(12, 12, 87.00, 87.00, 88.00, 87.33, 'Passed'),
(13, 13, 92.00, 95.00, 77.00, 88.00, 'Passed'),
(14, 14, 86.00, 77.00, 92.00, 85.00, 'Passed'),
(15, 15, 93.00, 84.00, 84.00, 87.00, 'Passed'),
(16, 16, 90.00, 79.00, 95.00, 88.00, 'Passed'),
(17, 17, 66.00, 61.00, 50.00, 59.00, 'Failed'),
(18, 18, 87.00, 86.00, 89.00, 87.33, 'Passed'),
(19, 19, 89.00, 77.00, 87.00, 84.33, 'Passed'),
(20, 20, 94.00, 92.00, NULL, NULL, 'Incomplete'),
(21, 21, 79.00, 88.00, 91.00, 86.00, 'Passed'),
(22, 22, 95.00, 90.00, 87.00, 90.67, 'Passed'),
(23, 23, 92.00, 83.00, 88.00, 87.67, 'Passed'),
(24, 24, 94.00, 90.00, 91.00, 91.67, 'Passed'),
(25, 25, 92.00, 75.00, 93.00, 86.67, 'Passed'),
(26, 26, 58.00, 56.00, 51.00, 55.00, 'Failed'),
(27, 27, 92.00, 96.00, 78.00, 88.67, 'Passed'),
(28, 28, 95.00, 88.00, 90.00, 91.00, 'Passed'),
(29, 29, 80.00, 90.00, 82.00, 84.00, 'Passed'),
(30, 30, 79.00, 95.00, 97.00, 90.33, 'Passed'),
(31, 31, 90.00, 96.00, 90.00, 92.00, 'Passed'),
(32, 32, 93.00, 83.00, 92.00, 89.33, 'Passed'),
(33, 33, 88.00, 96.00, NULL, NULL, 'Incomplete'),
(34, 34, 93.00, 95.00, 91.00, 93.00, 'Passed'),
(35, 35, 91.00, 87.00, 88.00, 88.67, 'Passed'),
(36, 36, 82.00, 84.00, 83.00, 83.00, 'Passed'),
(37, 37, 76.00, 76.00, 79.00, 77.00, 'Passed'),
(38, 38, 65.00, 66.00, 66.00, 65.67, 'Failed'),
(39, 39, 91.00, 86.00, 81.00, 86.00, 'Passed'),
(40, 40, 84.00, 97.00, 90.00, 90.33, 'Passed'),
(41, 41, 90.00, 91.00, NULL, NULL, 'Incomplete'),
(42, 42, 89.00, 92.00, 96.00, 92.33, 'Passed'),
(43, 43, 77.00, 84.00, 85.00, 82.00, 'Passed'),
(44, 44, 90.00, 78.00, 89.00, 85.67, 'Passed'),
(45, 45, 92.00, 83.00, 89.00, 88.00, 'Passed'),
(46, 46, 81.00, 88.00, 98.00, 89.00, 'Passed'),
(47, 47, 62.00, 54.00, 58.00, 58.00, 'Failed'),
(48, 48, 91.00, 86.00, 78.00, 85.00, 'Passed'),
(49, 49, 82.00, 88.00, 79.00, 83.00, 'Passed'),
(50, 50, 90.00, 75.00, 77.00, 80.67, 'Passed'),
(51, 51, 76.00, 89.00, 93.00, 86.00, 'Passed'),
(52, 52, 93.00, 77.00, 94.00, 88.00, 'Passed'),
(53, 53, 82.00, 82.00, 78.00, 80.67, 'Passed'),
(54, 54, 95.00, 76.00, 92.00, 87.67, 'Passed'),
(55, 55, NULL, NULL, NULL, NULL, 'Incomplete');

--
-- Triggers `grade`
--
DELIMITER $$
CREATE TRIGGER `trg_grade_after_update` AFTER UPDATE ON `grade` FOR EACH ROW BEGIN
    IF NOT (OLD.final_grade <=> NEW.final_grade) OR OLD.remarks <> NEW.remarks THEN
        INSERT INTO AuditLog (table_name, action_type, record_id, details)
        VALUES ('Grade', 'UPDATE', NEW.grade_id,
                CONCAT('Final grade ', IFNULL(OLD.final_grade, 'NULL'), ' -> ',
                       IFNULL(NEW.final_grade, 'NULL'), '; remarks ',
                       OLD.remarks, ' -> ', NEW.remarks));
    END IF;
END
$$
DELIMITER ;
DELIMITER $$
CREATE TRIGGER `trg_grade_before_update` BEFORE UPDATE ON `grade` FOR EACH ROW BEGIN
    SET NEW.final_grade = fn_compute_final_grade(NEW.prelim, NEW.midterm, NEW.final_exam);
    SET NEW.remarks     = fn_get_remarks(NEW.final_grade);
END
$$
DELIMITER ;

-- --------------------------------------------------------

--
-- Table structure for table `section`
--

CREATE TABLE `section` (
  `section_id` int(11) NOT NULL,
  `subject_id` int(11) NOT NULL,
  `teacher_id` int(11) DEFAULT NULL,
  `section_name` varchar(50) NOT NULL,
  `room` varchar(50) DEFAULT NULL,
  `schedule` varchar(100) DEFAULT NULL,
  `capacity` int(11) NOT NULL DEFAULT 40
) ;

--
-- Dumping data for table `section`
--

INSERT INTO `section` (`section_id`, `subject_id`, `teacher_id`, `section_name`, `room`, `schedule`, `capacity`) VALUES
(1, 1, 1, '11-Faith', 'Room 101', 'MWF 7:30-8:30', 40),
(2, 2, 2, '11-Faith', 'Room 102', 'MWF 8:30-9:30', 40),
(3, 3, 3, '11-Faith', 'Science Lab 1', 'TTh 7:30-9:00', 40),
(4, 4, 9, '11-Hope', 'Room 103', 'MWF 9:30-10:30', 40),
(5, 5, 6, '11-Hope', 'Gym', 'F 1:00-3:00', 40),
(6, 6, 7, '11-Hope', 'Computer Lab', 'TTh 9:00-10:30', 40),
(7, 7, 8, '12-Grace', 'Room 201', 'MWF 1:00-2:00', 40),
(8, 8, 4, '12-Grace', 'Room 202', 'TTh 1:00-2:30', 40),
(9, 9, 5, '12-Grace', 'Room 203', 'MWF 10:30-11:30', 40),
(10, 10, 4, '12-Grace', 'Room 204', 'TTh 10:30-12:00', 3),
(11, 2, 2, '11-Hope', 'Room 105', 'MWF 2:00-3:00', 40),
(12, 1, 1, '11-Hope', 'Room 106', 'TTh 2:30-4:00', 4);

-- --------------------------------------------------------

--
-- Table structure for table `student`
--

CREATE TABLE `student` (
  `student_id` int(11) NOT NULL,
  `user_id` int(11) NOT NULL,
  `first_name` varchar(50) NOT NULL,
  `last_name` varchar(50) NOT NULL,
  `email` varchar(100) NOT NULL,
  `contact_no` varchar(20) DEFAULT NULL,
  `address` text DEFAULT NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

--
-- Dumping data for table `student`
--

INSERT INTO `student` (`student_id`, `user_id`, `first_name`, `last_name`, `email`, `contact_no`, `address`) VALUES
(1, 12, 'Karlo Andrei', 'Saren', 'karloandrei.saren@student.harvesthouse.edu.ph', '09171230001', 'Brgy. Matina, Davao City'),
(2, 13, 'Christian Dave', 'Lupian', 'christiandave.lupian@student.harvesthouse.edu.ph', '09171230002', 'Brgy. Buhangin, Davao City'),
(3, 14, 'Paul Benedict', 'Tarranza', 'paulbenedict.tarranza@student.harvesthouse.edu.ph', '09171230003', 'Brgy. Talomo, Davao City'),
(4, 15, 'Tadashi', 'Yamagami', 'tadashi.yamagami@student.harvesthouse.edu.ph', '09171230004', 'Brgy. Bajada, Davao City'),
(5, 16, 'Angelica', 'Cruz', 'angelica.cruz@student.harvesthouse.edu.ph', '09171230005', 'Brgy. Toril, Davao City'),
(6, 17, 'Mikael', 'Torres', 'mikael.torres@student.harvesthouse.edu.ph', '09171230006', 'Brgy. Lanang, Davao City'),
(7, 18, 'Sofia', 'Ramos', 'sofia.ramos@student.harvesthouse.edu.ph', '09171230007', 'Brgy. Catalunan Grande, Davao City'),
(8, 19, 'Joshua', 'Garcia', 'joshua.garcia@student.harvesthouse.edu.ph', '09171230008', 'Brgy. Mintal, Davao City'),
(9, 20, 'Bianca', 'Flores', 'bianca.flores@student.harvesthouse.edu.ph', '09171230009', 'Brgy. Ecoland, Davao City'),
(10, 21, 'Nathan', 'Castillo', 'nathan.castillo@student.harvesthouse.edu.ph', '09171230010', 'Brgy. Sasa, Davao City'),
(11, 22, 'Kyla', 'Domingo', 'kyla.domingo@student.harvesthouse.edu.ph', '09171230011', 'Brgy. Panacan, Davao City'),
(12, 23, 'Elijah', 'Mercado', 'elijah.mercado@student.harvesthouse.edu.ph', '09171230012', 'Brgy. Maa, Davao City'),
(13, 24, 'Hannah', 'Pascual', 'hannah.pascual@student.harvesthouse.edu.ph', '09171230013', 'Brgy. Obrero, Davao City'),
(14, 25, 'Gabriel', 'Lim', 'gabriel.lim@student.harvesthouse.edu.ph', '09171230014', 'Brgy. Agdao, Davao City'),
(15, 26, 'Isabella', 'Tan', 'isabella.tan@student.harvesthouse.edu.ph', '09171230015', 'Brgy. Baliok, Davao City'),
(16, 27, 'Rey', 'Dela Cruz', 'rey.delacruz@student.harvesthouse.edu.ph', '09171230016', 'Brgy. Tugbok, Davao City'),
(17, 28, 'Karlo', 'Saren', 'karlusarn@gmail.com', '09479354501', 'Davao');

-- --------------------------------------------------------

--
-- Table structure for table `subject`
--

CREATE TABLE `subject` (
  `subject_id` int(11) NOT NULL,
  `subject_code` varchar(20) NOT NULL,
  `description` varchar(255) NOT NULL,
  `units` int(11) NOT NULL DEFAULT 3
) ;

--
-- Dumping data for table `subject`
--

INSERT INTO `subject` (`subject_id`, `subject_code`, `description`, `units`) VALUES
(1, 'ORALCOM', 'Oral Communication in Context', 3),
(2, 'GENMATH', 'General Mathematics', 3),
(3, 'ELS', 'Earth and Life Science', 3),
(4, 'IPHP', 'Introduction to the Philosophy of the Human Person', 3),
(5, 'PEH', 'Physical Education and Health', 2),
(6, 'EMPTECH', 'Empowerment Technologies', 3),
(7, 'PRACRES1', 'Practical Research 1', 3),
(8, 'STATPROB', 'Statistics and Probability', 3),
(9, 'UCSP', 'Understanding Culture, Society and Politics', 3),
(10, 'PRECAL', 'Pre-Calculus', 3);

-- --------------------------------------------------------

--
-- Table structure for table `teacher`
--

CREATE TABLE `teacher` (
  `teacher_id` int(11) NOT NULL,
  `user_id` int(11) NOT NULL,
  `first_name` varchar(50) NOT NULL,
  `last_name` varchar(50) NOT NULL,
  `email` varchar(100) NOT NULL,
  `department` varchar(100) DEFAULT NULL
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

--
-- Dumping data for table `teacher`
--

INSERT INTO `teacher` (`teacher_id`, `user_id`, `first_name`, `last_name`, `email`, `department`) VALUES
(1, 2, 'Maria', 'Santos', 'maria.santos@harvesthouse.edu.ph', 'English'),
(2, 3, 'Jose', 'Reyes', 'jose.reyes@harvesthouse.edu.ph', 'Mathematics'),
(3, 4, 'Ana', 'Villanueva', 'ana.villanueva@harvesthouse.edu.ph', 'Science'),
(4, 5, 'Carlo', 'Mendoza', 'carlo.mendoza@harvesthouse.edu.ph', 'Mathematics'),
(5, 6, 'Liza', 'Fernandez', 'liza.fernandez@harvesthouse.edu.ph', 'Social Studies'),
(6, 7, 'Ramon', 'Dizon', 'ramon.dizon@harvesthouse.edu.ph', 'Physical Education'),
(7, 8, 'Grace', 'Aquino', 'grace.aquino@harvesthouse.edu.ph', 'Information Technology'),
(8, 9, 'Paolo', 'Navarro', 'paolo.navarro@harvesthouse.edu.ph', 'Research'),
(9, 10, 'Teresa', 'Bautista', 'teresa.bautista@harvesthouse.edu.ph', 'Humanities'),
(10, 11, 'Mark', 'Gonzales', 'mark.gonzales@harvesthouse.edu.ph', 'Science');

-- --------------------------------------------------------

--
-- Table structure for table `useraccount`
--

CREATE TABLE `useraccount` (
  `user_id` int(11) NOT NULL,
  `username` varchar(50) NOT NULL,
  `password_hash` varchar(255) NOT NULL,
  `role` enum('Admin','Teacher','Student') NOT NULL,
  `is_active` tinyint(1) NOT NULL DEFAULT 1,
  `created_at` timestamp NOT NULL DEFAULT current_timestamp()
) ;

--
-- Dumping data for table `useraccount`
--

INSERT INTO `useraccount` (`user_id`, `username`, `password_hash`, `role`, `is_active`, `created_at`) VALUES
(1, 'admin', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Admin', 1, '2026-12-07 05:05:47'),
(2, 'teacher01', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Teacher', 1, '2026-12-07 05:05:47'),
(3, 'teacher02', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Teacher', 1, '2026-12-07 05:05:47'),
(4, 'teacher03', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Teacher', 1, '2026-12-07 05:05:47'),
(5, 'teacher04', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Teacher', 1, '2026-12-07 05:05:47'),
(6, 'teacher05', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Teacher', 1, '2026-12-07 05:05:47'),
(7, 'teacher06', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Teacher', 1, '2026-12-07 05:05:47'),
(8, 'teacher07', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Teacher', 1, '2026-12-07 05:05:47'),
(9, 'teacher08', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Teacher', 1, '2026-12-07 05:05:47'),
(10, 'teacher09', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Teacher', 1, '2026-12-07 05:05:47'),
(11, 'teacher10', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Teacher', 1, '2026-12-07 05:05:47'),
(12, 'student01', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Student', 1, '2026-12-07 05:05:47'),
(13, 'student02', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Student', 1, '2026-12-07 05:05:47'),
(14, 'student03', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Student', 1, '2026-12-07 05:05:47'),
(15, 'student04', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Student', 1, '2026-12-07 05:05:47'),
(16, 'student05', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Student', 1, '2026-12-07 05:05:47'),
(17, 'student06', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Student', 1, '2026-12-07 05:05:47'),
(18, 'student07', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Student', 1, '2026-12-07 05:05:47'),
(19, 'student08', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Student', 1, '2026-12-07 05:05:47'),
(20, 'student09', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Student', 1, '2026-12-07 05:05:47'),
(21, 'student10', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Student', 1, '2026-12-07 05:05:47'),
(22, 'student11', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Student', 1, '2026-12-07 05:05:47'),
(23, 'student12', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Student', 1, '2026-12-07 05:05:47'),
(24, 'student13', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Student', 1, '2026-12-07 05:05:47'),
(25, 'student14', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Student', 1, '2026-12-07 05:05:47'),
(26, 'student15', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Student', 1, '2026-12-07 05:05:47'),
(27, 'student16', '$2b$12$4HknPif94V3DUd8DAe9VsuqmXaufJzuvLA3487UaNCocRzKSBbDYq', 'Student', 0, '2026-12-07 05:05:47'),
(28, 'karlo', '$2y$10$TQGfajymuxdbe/C57Rt5/OVg0Z7EQefBNC6r4jXcFT1U3UYIHlvLm', 'Student', 1, '2026-12-07 05:25:56');

--
-- Indexes for dumped tables
--

--
-- Indexes for table `auditlog`
--
ALTER TABLE `auditlog`
  ADD PRIMARY KEY (`audit_id`),
  ADD KEY `audit_table_idx` (`table_name`,`performed_at`);

--
-- Indexes for table `enrollment`
--
ALTER TABLE `enrollment`
  ADD PRIMARY KEY (`enroll_id`),
  ADD UNIQUE KEY `uq_enrollment` (`student_id`,`section_id`,`school_year`,`semester`),
  ADD KEY `fk_enroll_section` (`section_id`),
  ADD KEY `sy_idx` (`school_year`,`semester`);

--
-- Indexes for table `grade`
--
ALTER TABLE `grade`
  ADD PRIMARY KEY (`grade_id`),
  ADD UNIQUE KEY `uq_grade_enroll` (`enroll_id`);

--
-- Indexes for table `section`
--
ALTER TABLE `section`
  ADD PRIMARY KEY (`section_id`),
  ADD UNIQUE KEY `uq_section_subject_name` (`subject_id`,`section_name`),
  ADD KEY `fk_section_teacher` (`teacher_id`);

--
-- Indexes for table `student`
--
ALTER TABLE `student`
  ADD PRIMARY KEY (`student_id`),
  ADD UNIQUE KEY `uq_student_user` (`user_id`),
  ADD UNIQUE KEY `uq_student_email` (`email`),
  ADD KEY `stud_name_idx` (`last_name`,`first_name`);

--
-- Indexes for table `subject`
--
ALTER TABLE `subject`
  ADD PRIMARY KEY (`subject_id`),
  ADD UNIQUE KEY `uq_subject_code` (`subject_code`);

--
-- Indexes for table `teacher`
--
ALTER TABLE `teacher`
  ADD PRIMARY KEY (`teacher_id`),
  ADD UNIQUE KEY `uq_teacher_user` (`user_id`),
  ADD UNIQUE KEY `uq_teacher_email` (`email`),
  ADD KEY `teacher_name_idx` (`last_name`,`first_name`);

--
-- Indexes for table `useraccount`
--
ALTER TABLE `useraccount`
  ADD PRIMARY KEY (`user_id`),
  ADD UNIQUE KEY `uq_user_username` (`username`);

--
-- AUTO_INCREMENT for dumped tables
--

--
-- AUTO_INCREMENT for table `auditlog`
--
ALTER TABLE `auditlog`
  MODIFY `audit_id` int(11) NOT NULL AUTO_INCREMENT, AUTO_INCREMENT=54;

--
-- AUTO_INCREMENT for table `enrollment`
--
ALTER TABLE `enrollment`
  MODIFY `enroll_id` int(11) NOT NULL AUTO_INCREMENT;

--
-- AUTO_INCREMENT for table `grade`
--
ALTER TABLE `grade`
  MODIFY `grade_id` int(11) NOT NULL AUTO_INCREMENT;

--
-- AUTO_INCREMENT for table `section`
--
ALTER TABLE `section`
  MODIFY `section_id` int(11) NOT NULL AUTO_INCREMENT;

--
-- AUTO_INCREMENT for table `student`
--
ALTER TABLE `student`
  MODIFY `student_id` int(11) NOT NULL AUTO_INCREMENT, AUTO_INCREMENT=18;

--
-- AUTO_INCREMENT for table `subject`
--
ALTER TABLE `subject`
  MODIFY `subject_id` int(11) NOT NULL AUTO_INCREMENT;

--
-- AUTO_INCREMENT for table `teacher`
--
ALTER TABLE `teacher`
  MODIFY `teacher_id` int(11) NOT NULL AUTO_INCREMENT, AUTO_INCREMENT=11;

--
-- AUTO_INCREMENT for table `useraccount`
--
ALTER TABLE `useraccount`
  MODIFY `user_id` int(11) NOT NULL AUTO_INCREMENT;

--
-- Constraints for dumped tables
--

--
-- Constraints for table `enrollment`
--
ALTER TABLE `enrollment`
  ADD CONSTRAINT `fk_enroll_section` FOREIGN KEY (`section_id`) REFERENCES `section` (`section_id`) ON DELETE CASCADE ON UPDATE CASCADE,
  ADD CONSTRAINT `fk_enroll_student` FOREIGN KEY (`student_id`) REFERENCES `student` (`student_id`) ON DELETE CASCADE ON UPDATE CASCADE;

--
-- Constraints for table `grade`
--
ALTER TABLE `grade`
  ADD CONSTRAINT `fk_grade_enroll` FOREIGN KEY (`enroll_id`) REFERENCES `enrollment` (`enroll_id`) ON DELETE CASCADE ON UPDATE CASCADE;

--
-- Constraints for table `section`
--
ALTER TABLE `section`
  ADD CONSTRAINT `fk_section_subject` FOREIGN KEY (`subject_id`) REFERENCES `subject` (`subject_id`) ON DELETE CASCADE ON UPDATE CASCADE,
  ADD CONSTRAINT `fk_section_teacher` FOREIGN KEY (`teacher_id`) REFERENCES `teacher` (`teacher_id`) ON DELETE SET NULL ON UPDATE CASCADE;

--
-- Constraints for table `student`
--
ALTER TABLE `student`
  ADD CONSTRAINT `fk_student_user` FOREIGN KEY (`user_id`) REFERENCES `useraccount` (`user_id`) ON DELETE CASCADE ON UPDATE CASCADE;

--
-- Constraints for table `teacher`
--
ALTER TABLE `teacher`
  ADD CONSTRAINT `fk_teacher_user` FOREIGN KEY (`user_id`) REFERENCES `useraccount` (`user_id`) ON DELETE CASCADE ON UPDATE CASCADE;
--
-- CHECK constraints
--
ALTER TABLE `useraccount` ADD CONSTRAINT `chk_username` CHECK (CHAR_LENGTH(`username`) >= 4);
ALTER TABLE `subject` ADD CONSTRAINT `chk_units` CHECK (`units` BETWEEN 1 AND 6);
ALTER TABLE `section` ADD CONSTRAINT `chk_capacity` CHECK (`capacity` BETWEEN 1 AND 100);
ALTER TABLE `enrollment` ADD CONSTRAINT `chk_school_year` CHECK (`school_year` REGEXP '^[0-9]{4}-[0-9]{4}$');
ALTER TABLE `grade` ADD CONSTRAINT `chk_scores` CHECK (
  (`prelim` IS NULL OR `prelim` BETWEEN 0 AND 100) AND
  (`midterm` IS NULL OR `midterm` BETWEEN 0 AND 100) AND
  (`final_exam` IS NULL OR `final_exam` BETWEEN 0 AND 100) AND
  (`final_grade` IS NULL OR `final_grade` BETWEEN 0 AND 100));
COMMIT;

/*!40101 SET CHARACTER_SET_CLIENT=@OLD_CHARACTER_SET_CLIENT */;
/*!40101 SET CHARACTER_SET_RESULTS=@OLD_CHARACTER_SET_RESULTS */;
/*!40101 SET COLLATION_CONNECTION=@OLD_COLLATION_CONNECTION */;
